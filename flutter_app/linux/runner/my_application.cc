#include "my_application.h"

#include "desktop_session.h"
#include "maprisma_window.h"
#include "mpris.h"

#include <errno.h>
#include <fcntl.h>
#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif
#include <glib/gstdio.h>
#include <sys/stat.h>
#include <unistd.h>

#include "flutter/generated_plugin_registrant.h"

// Maprisma Radio's window: single-instance GApplication (com.maprisma.Radio), resizable RGBA
// window (min 600x540, see kMinWidth), live-themed GTK header bar, and the "maprisma-radio/window" method
// channel (titlebar, hide, size, geometry, title, busy, guard, close, open, control).
//
// `--control play|pause|stop`: sends a playback command to Dart without showing/raising the
// window. On cold start, `--control play` starts hidden (hide_on_first_frame = TRUE); cold
// `--control pause` or `--control stop` exits immediately without launching the window.

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* window_channel;
  MprisBridge* mpris;
  gboolean busy;
  gboolean guard;
  gboolean closing;
  gboolean starting;
  gboolean hide_on_first_frame;
  gboolean floating;
  gboolean mapped_floating;
  gboolean full_was_maximized;
  gboolean topmost;
  guint hypr_sync_timer;
  gint hypr_sync_tries;
  gint min_width;
  gint min_height;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static GtkWindow* main_window(GApplication* application) {
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  return windows == nullptr ? nullptr : GTK_WINDOW(windows->data);
}

// Smallest window the Flutter layout supports without cut-off or overflowing
// controls: 600x480 for the Flutter view, plus room for the GTK header bar
// (tiling window managers may still give the window less).
// Minimum full-window size (600x540 logical px, incl. room for the GTK header bar).
static constexpr gint kMinWidth = 600;
static constexpr gint kMinHeight = 540;
static constexpr const gchar* kWidgetAppId = "com.maprisma.Radio.Widget";

// Find the end of a JSON string starting at opening quote `p`.
static const gchar* json_skip_string(const gchar* p) {
  if (*p != '"') return p;
  p++;
  while (*p != '\0') {
    if (*p == '\\' && p[1] != '\0') {
      p += 2;
      continue;
    }
    if (*p == '"') return p + 1;
    p++;
  }
  return p;
}

// Find a top-level key (at brace depth 1 inside `obj_start..obj_end`) and return
// a pointer to the first non-whitespace byte of its value, or nullptr.
static const gchar* json_obj_top_value(const gchar* obj_start, const gchar* obj_end,
                                       const gchar* key) {
  const gsize key_len = strlen(key);
  gint depth = 0;
  const gchar* p = obj_start;
  while (p < obj_end) {
    const gchar c = *p;
    if (c == '"') {
      const gchar* s_start = p + 1;
      const gchar* after = json_skip_string(p);
      if (depth == 1 && after > s_start && (gsize)(after - 1 - s_start) == key_len &&
          strncmp(s_start, key, key_len) == 0) {
        const gchar* q = after;
        while (q < obj_end && g_ascii_isspace(*q)) q++;
        if (q < obj_end && *q == ':') {
          q++;
          while (q < obj_end && g_ascii_isspace(*q)) q++;
          return q < obj_end ? q : nullptr;
        }
      }
      p = after;
      continue;
    }
    if (c == '{' || c == '[') depth++;
    else if (c == '}' || c == ']') depth--;
    p++;
  }
  return nullptr;
}

static gboolean hyprctl_find_client(gchar** out_address, gboolean* out_pinned,
                                    gboolean* out_floating) {
  if (out_address != nullptr) *out_address = nullptr;
  if (out_pinned != nullptr) *out_pinned = FALSE;
  if (out_floating != nullptr) *out_floating = FALSE;
  g_autofree gchar* hyprctl = g_find_program_in_path("hyprctl");
  if (hyprctl == nullptr) return FALSE;
  const gchar* argv[] = {hyprctl, "-j", "clients", nullptr};
  g_autofree gchar* stdout_buf = nullptr;
  gint exit_status = 0;
  if (!g_spawn_sync(nullptr, const_cast<gchar**>(argv), nullptr,
                    G_SPAWN_STDERR_TO_DEV_NULL, nullptr, nullptr, &stdout_buf,
                    nullptr, &exit_status, nullptr) ||
      exit_status != 0 || stdout_buf == nullptr) {
    return FALSE;
  }
  const gint self_pid = (gint)getpid();
  gint array_depth = 0;
  const gchar* p = stdout_buf;
  while (*p != '\0') {
    if (*p == '"') {
      p = json_skip_string(p);
      continue;
    }
    if (*p == '[') {
      array_depth++;
      p++;
      continue;
    }
    if (*p == ']') {
      array_depth--;
      p++;
      continue;
    }
    if (*p == '{' && array_depth == 1) {
      const gchar* obj_start = p;
      gint obj_depth = 0;
      while (*p != '\0') {
        if (*p == '"') {
          p = json_skip_string(p);
          continue;
        }
        if (*p == '{' || *p == '[') obj_depth++;
        else if (*p == '}' || *p == ']') {
          obj_depth--;
          if (obj_depth == 0) {
            p++;
            break;
          }
        }
        p++;
      }
      const gchar* obj_end = p;
      const gchar* pid_val = json_obj_top_value(obj_start, obj_end, "pid");
      if (pid_val == nullptr) continue;
      char* endptr = nullptr;
      const long pid = strtol(pid_val, &endptr, 10);
      if (endptr == pid_val || pid != self_pid) continue;
      const gchar* addr_val = json_obj_top_value(obj_start, obj_end, "address");
      if (addr_val == nullptr || *addr_val != '"') continue;
      const gchar* addr_end = json_skip_string(addr_val);
      if (addr_end <= addr_val + 2) continue;
      if (out_address != nullptr) {
        *out_address = g_strndup(addr_val + 1, (gsize)(addr_end - addr_val - 2));
      }
      if (out_pinned != nullptr) {
        const gchar* pin_val = json_obj_top_value(obj_start, obj_end, "pinned");
        *out_pinned = pin_val != nullptr && g_str_has_prefix(pin_val, "true");
      }
      if (out_floating != nullptr) {
        const gchar* flt_val = json_obj_top_value(obj_start, obj_end, "floating");
        *out_floating = flt_val != nullptr && g_str_has_prefix(flt_val, "true");
      }
      return TRUE;
    }
    p++;
  }
  return FALSE;
}

static void hyprctl_dispatch(const gchar* dispatcher, const gchar* arg) {
  g_autofree gchar* hyprctl = g_find_program_in_path("hyprctl");
  if (hyprctl == nullptr) return;
  const gchar* argv[] = {hyprctl, "dispatch", dispatcher, arg, nullptr};
  g_spawn_sync(nullptr, const_cast<gchar**>(argv), nullptr,
               static_cast<GSpawnFlags>(G_SPAWN_STDOUT_TO_DEV_NULL | G_SPAWN_STDERR_TO_DEV_NULL),
               nullptr, nullptr, nullptr, nullptr, nullptr, nullptr);
}

static gboolean on_cosmic() {
  const gchar* current = g_getenv("XDG_CURRENT_DESKTOP");
  if (current == nullptr || current[0] == '\0') return FALSE;
  g_auto(GStrv) names = g_strsplit(current, ":", -1);
  for (gchar** n = names; *n != nullptr; n++) {
    if (g_ascii_strcasecmp(*n, "COSMIC") == 0) return TRUE;
  }
  return FALSE;
}

static const gchar* ron_skip_ws_and_comments(const gchar* p, gboolean* out_ok) {
  while (*p != '\0') {
    if (g_ascii_isspace(*p)) {
      p++;
      continue;
    }
    if (*p == '/' && p[1] == '/') {
      p += 2;
      while (*p != '\0' && *p != '\n') p++;
      continue;
    }
    if (*p == '/' && p[1] == '*') {
      p += 2;
      gint cdepth = 1;
      while (*p != '\0' && cdepth > 0) {
        if (*p == '/' && p[1] == '*') {
          cdepth++;
          p += 2;
        } else if (*p == '*' && p[1] == '/') {
          cdepth--;
          p += 2;
        } else {
          p++;
        }
      }
      if (cdepth != 0) {
        *out_ok = FALSE;
        return p;
      }
      continue;
    }
    break;
  }
  return p;
}

static gboolean write_all_fd(int fd, const gchar* data, gsize len) {
  gsize off = 0;
  while (off < len) {
    const ssize_t n = write(fd, data + off, len - off);
    if (n < 0) {
      if (errno == EINTR) continue;
      return FALSE;
    }
    off += (gsize)n;
  }
  return TRUE;
}

// Register com.maprisma.Radio.Widget in COSMIC's tiling_exception_custom so that
// cosmic-comp opens the widget player as a floating overlay even when autotile is on.
// Preserves any existing user rules and leaves the file untouched if our appid is already listed
// or if the file's top-level RON list structure cannot be safely established.
static void ensure_cosmic_widget_floating_rule() {
  if (!on_cosmic()) return;
  const gchar* xdg = g_getenv("XDG_CONFIG_HOME");
  g_autofree gchar* dir = (xdg != nullptr && xdg[0] == '/')
      ? g_build_filename(xdg, "cosmic", "com.system76.CosmicSettings.WindowRules", "v1", nullptr)
      : g_build_filename(g_get_home_dir(), ".config", "cosmic",
                         "com.system76.CosmicSettings.WindowRules", "v1", nullptr);
  g_autofree gchar* path = g_build_filename(dir, "tiling_exception_custom", nullptr);
  static constexpr const gchar* kEntry =
      "    (\n"
      "        appid: \"com.maprisma.Radio.Widget\",\n"
      "        title: \".*\",\n"
      "        enabled: true,\n"
      "    ),\n";

  g_autofree gchar* existing = nullptr;
  struct stat orig_st = {};
  gboolean had_existing = FALSE;
  const int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
  if (fd >= 0) {
    if (fstat(fd, &orig_st) != 0 || !S_ISREG(orig_st.st_mode) || orig_st.st_size < 0 ||
        orig_st.st_size > 256 * 1024) {
      close(fd);
      return;
    }
    had_existing = TRUE;
    const gsize cap = (gsize)orig_st.st_size;
    existing = (gchar*)g_malloc(cap + 1);
    gsize total = 0;
    while (total < cap) {
      const ssize_t n = read(fd, existing + total, cap - total);
      if (n < 0) {
        if (errno == EINTR) continue;
        close(fd);
        return;
      }
      if (n == 0) break;
      total += (gsize)n;
    }
    close(fd);
    if (total != cap) return;
    existing[total] = '\0';
  } else if (errno != ENOENT) {
    return;
  }

  g_autofree gchar* updated = nullptr;
  if (existing != nullptr) {
    // Require an unambiguous top-level RON list `[ ... ]` (only whitespace/comments before '['
    // and after ']'), ignore comments/strings, and check actual `appid: "com.maprisma.Radio.Widget"`
    // fields before deciding to insert.
    gboolean ok = TRUE;
    const gchar* p = ron_skip_ws_and_comments(existing, &ok);
    if (!ok || *p != '[') return;
    gint depth = 1;
    const gchar* close_bracket = nullptr;
    const gchar* last_sig_end = p + 1;
    gchar last_sig_char = '[';
    p++;
    while (*p != '\0') {
      p = ron_skip_ws_and_comments(p, &ok);
      if (!ok) return;
      if (*p == '\0') break;
      if (*p == '"') {
        const gchar* after = json_skip_string(p);
        last_sig_char = '"';
        last_sig_end = after;
        p = after;
        continue;
      }
      if (*p == '[') {
        depth++;
        last_sig_char = '[';
        last_sig_end = p + 1;
        p++;
        continue;
      }
      if (*p == ']') {
        depth--;
        if (depth == 0) {
          close_bracket = p;
          p++;
          break;
        }
        last_sig_char = ']';
        last_sig_end = p + 1;
        p++;
        continue;
      }
      if (g_ascii_isalpha(*p) || *p == '_') {
        const gchar* id_start = p;
        while (g_ascii_isalnum(*p) || *p == '_') p++;
        const gsize id_len = (gsize)(p - id_start);
        last_sig_char = 'a';
        last_sig_end = p;
        if (id_len == 5 && strncmp(id_start, "appid", 5) == 0) {
          const gchar* q = ron_skip_ws_and_comments(p, &ok);
          if (!ok) return;
          if (*q == ':') {
            q = ron_skip_ws_and_comments(q + 1, &ok);
            if (!ok) return;
            if (*q == '"') {
              const gchar* s_end = json_skip_string(q);
              const gsize val_len = s_end >= q + 2 ? (gsize)(s_end - q - 2) : 0;
              if (val_len == strlen(kWidgetAppId) &&
                  strncmp(q + 1, kWidgetAppId, val_len) == 0) {
                return;
              }
            }
          }
        }
        continue;
      }
      last_sig_char = *p;
      last_sig_end = p + 1;
      p++;
    }
    if (depth != 0 || close_bracket == nullptr) return;
    p = ron_skip_ws_and_comments(p, &ok);
    if (!ok || *p != '\0') return;
    if (last_sig_char != '[' && last_sig_char != ',') {
      g_autofree gchar* before_comma = g_strndup(existing, (gsize)(last_sig_end - existing));
      g_autofree gchar* between =
          g_strndup(last_sig_end, (gsize)(close_bracket - last_sig_end));
      updated = g_strdup_printf("%s,%s\n%s%s", before_comma, between, kEntry, close_bracket);
    } else {
      g_autofree gchar* prefix = g_strndup(existing, (gsize)(close_bracket - existing));
      updated = g_strdup_printf("%s\n%s%s", prefix, kEntry, close_bracket);
    }
  } else {
    updated = g_strdup_printf("[\n%s]\n", kEntry);
  }

  if (g_mkdir_with_parents(dir, 0700) != 0) return;
  const gsize out_len = strlen(updated);
  if (!had_existing) {
    // Only create if still absent so we never clobber a concurrent writer.
    const int new_fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
    if (new_fd < 0) return;
    const gboolean wrote = write_all_fd(new_fd, updated, out_len);
    close(new_fd);
    if (!wrote) g_unlink(path);
    return;
  }

  g_autofree gchar* tmp_tmpl = g_build_filename(dir, ".tiling_exception_custom.XXXXXX", nullptr);
  const int tmp_fd = g_mkstemp_full(tmp_tmpl, O_CLOEXEC, 0644);
  if (tmp_fd < 0) return;
  const gboolean wrote = write_all_fd(tmp_fd, updated, out_len);
  close(tmp_fd);
  if (!wrote) {
    g_unlink(tmp_tmpl);
    return;
  }
  struct stat cur_st = {};
  if (lstat(path, &cur_st) != 0 || cur_st.st_dev != orig_st.st_dev ||
      cur_st.st_ino != orig_st.st_ino || cur_st.st_size != orig_st.st_size ||
      cur_st.st_mtim.tv_sec != orig_st.st_mtim.tv_sec ||
      cur_st.st_mtim.tv_nsec != orig_st.st_mtim.tv_nsec) {
    // Another writer modified the rules file since we read it; do not overwrite it.
    g_unlink(tmp_tmpl);
    return;
  }
  if (g_rename(tmp_tmpl, path) != 0) {
    g_unlink(tmp_tmpl);
  }
}

static void apply_wayland_app_id(GtkWindow* window, const gchar* app_id) {
  g_set_prgname(app_id);
#ifdef GDK_WINDOWING_WAYLAND
  if (window == nullptr) return;
  GdkWindow* gdk_win = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_win != nullptr && GDK_IS_WAYLAND_WINDOW(gdk_win)) {
    gdk_wayland_window_set_application_id(gdk_win, app_id);
    gdk_display_flush(gdk_window_get_display(gdk_win));
  }
#else
  (void)window;
#endif
}

static gboolean settings_default_view_is_floating() {
  const gchar* xdg = g_getenv("XDG_CONFIG_HOME");
  g_autofree gchar* path = (xdg != nullptr && xdg[0] == '/')
      ? g_build_filename(xdg, "maprisma-radio", "settings.json", nullptr)
      : g_build_filename(g_get_home_dir(), ".config", "maprisma-radio", "settings.json", nullptr);
  const int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) return FALSE;
  struct stat st = {};
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
      st.st_size > 64 * 1024) {
    close(fd);
    return FALSE;
  }
  const gsize cap = (gsize)st.st_size;
  g_autofree gchar* contents = (gchar*)g_malloc(cap + 1);
  gsize total = 0;
  while (total < cap) {
    const ssize_t n = read(fd, contents + total, cap - total);
    if (n <= 0) break;
    total += (gsize)n;
  }
  close(fd);
  contents[total] = '\0';
  if (strstr(contents, "\"default_view\"") != nullptr) {
    return strstr(contents, "\"default_view\":\"widget\"") != nullptr ||
           strstr(contents, "\"default_view\": \"widget\"") != nullptr ||
           strstr(contents, "\"default_view\":\"small\"") != nullptr ||
           strstr(contents, "\"default_view\": \"small\"") != nullptr;
  }
  return strstr(contents, "\"start_small_view\":true") != nullptr ||
         strstr(contents, "\"start_small_view\": true") != nullptr;
}

static gboolean point_on_any_monitor(gint x, gint y) {
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr) return TRUE;
  const gint n = gdk_display_get_n_monitors(display);
  if (n <= 0) return TRUE;
  for (gint i = 0; i < n; i++) {
    GdkMonitor* mon = gdk_display_get_monitor(display, i);
    if (mon == nullptr) continue;
    GdkRectangle area = {};
    gdk_monitor_get_geometry(mon, &area);
    // Require at least 48px inside monitor bounds so titlebar stays reachable.
    if (x >= area.x && x < area.x + area.width - 48 &&
        y >= area.y && y < area.y + area.height - 48) {
      return TRUE;
    }
  }
  return FALSE;
}

static gboolean hypr_sync_retry_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (!maprisma_on_hyprland()) {
    self->hypr_sync_timer = 0;
    return G_SOURCE_REMOVE;
  }
  g_autofree gchar* addr = nullptr;
  gboolean pinned = FALSE;
  gboolean floating = FALSE;
  if (hyprctl_find_client(&addr, &pinned, &floating)) {
    g_autofree gchar* target = g_strdup_printf("address:%s", addr);
    if (self->floating && !floating) hyprctl_dispatch("setfloating", target);
    if (pinned != self->topmost) hyprctl_dispatch("pin", target);
    self->hypr_sync_timer = 0;
    return G_SOURCE_REMOVE;
  }
  if (++self->hypr_sync_tries >= 6) {
    self->hypr_sync_timer = 0;
    return G_SOURCE_REMOVE;
  }
  return G_SOURCE_CONTINUE;
}

static void schedule_hypr_sync(MyApplication* self) {
  if (!maprisma_on_hyprland()) return;
  if (!self->floating && !self->topmost) return;
  if (self->hypr_sync_timer != 0) {
    g_source_remove(self->hypr_sync_timer);
    self->hypr_sync_timer = 0;
  }
  self->hypr_sync_tries = 0;
  if (hypr_sync_retry_cb(self) == G_SOURCE_CONTINUE) {
    self->hypr_sync_timer = g_timeout_add(120, hypr_sync_retry_cb, self);
  }
}

// Shows and presents an existing main window, re-mapping its FlView child when it was
// hidden so Wayland re-attaches the Flutter surface and restores keyboard focus.
static void show_main_window(GtkWindow* window) {
  const gboolean was_visible = gtk_widget_get_visible(GTK_WIDGET(window));
  gtk_widget_show(GTK_WIDGET(window));
  gtk_window_present(window);
  if (GtkWidget* child = gtk_bin_get_child(GTK_BIN(window))) {
    if (!was_visible) {
      gtk_widget_hide(child);
      gtk_widget_show(child);
    }
    gtk_widget_grab_focus(child);
  }
}

static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(name, "titlebar") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
                   fl_value_get_bool(args), nullptr);
    } else if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* dark = fl_value_lookup_string(args, "dark");
      if (dark != nullptr && fl_value_get_type(dark) == FL_VALUE_TYPE_BOOL) {
        g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
                     fl_value_get_bool(dark), nullptr);
      }
      const gchar* bg = maprisma_hex_arg(args, "background");
      const gchar* fg = maprisma_hex_arg(args, "foreground");
      const gchar* border = maprisma_hex_arg(args, "border");
      if (bg != nullptr && fg != nullptr) maprisma_set_header_colors(bg, fg, border != nullptr ? border : bg);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "hide") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_widget_hide(GTK_WIDGET(window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "size") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
        fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      maprisma_resize_clamped(window, (gint)fl_value_get_int(fl_value_get_list_value(args, 0)),
                              (gint)fl_value_get_int(fl_value_get_list_value(args, 1)),
                              self->min_width, self->min_height);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "min_size") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    GtkWindow* window = main_window(g_application_get_default());
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
        fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      const gint next_w = MAX(300, (gint)fl_value_get_int(fl_value_get_list_value(args, 0)));
      const gint next_h = MAX(110, (gint)fl_value_get_int(fl_value_get_list_value(args, 1)));
      self->min_width = next_w;
      self->min_height = next_h;
      if (window != nullptr) {
        GdkGeometry hints = {};
        hints.min_width = self->min_width;
        hints.min_height = self->min_height;
        gtk_window_set_geometry_hints(window, nullptr, &hints, GDK_HINT_MIN_SIZE);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "busy") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) self->busy = fl_value_get_bool(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "guard") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) self->guard = fl_value_get_bool(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "close") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    self->closing = TRUE;
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_window_close(window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "title") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      const gchar* title = fl_value_get_string(args);
      gtk_window_set_title(window, title);
      GtkWidget* bar = gtk_window_get_titlebar(window);
      if (bar != nullptr && GTK_IS_HEADER_BAR(bar)) gtk_header_bar_set_title(GTK_HEADER_BAR(bar), title);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "float") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      const gboolean is_float = fl_value_get_bool(args);
      self->floating = is_float;
      if (is_float) ensure_cosmic_widget_floating_rule();
      GtkWindow* window = main_window(g_application_get_default());
      if (window != nullptr) {
        if (is_float) {
          if (gtk_window_is_maximized(window)) {
            self->full_was_maximized = TRUE;
            gtk_window_unmaximize(window);
          }
        } else if (self->full_was_maximized) {
          self->full_was_maximized = FALSE;
          gtk_window_maximize(window);
        }
      }
      if (on_cosmic() && window != nullptr && gtk_widget_get_mapped(GTK_WIDGET(window)) &&
          self->mapped_floating != is_float) {
        // COSMIC evaluates tiling_exception_custom when an xdg_toplevel is mapped.
        // Re-map the window with the updated Wayland app_id so cosmic-comp moves it
        // cleanly between the tiling tree and the floating overlay layer.
        gtk_widget_hide(GTK_WIDGET(window));
        apply_wayland_app_id(window, is_float ? kWidgetAppId : APPLICATION_ID);
        if (is_float) {
          gtk_window_set_default_size(window, 380, 520);
          gtk_window_resize(window, 380, 520);
        }
        show_main_window(window);
      } else {
        apply_wayland_app_id(window, is_float ? kWidgetAppId : APPLICATION_ID);
      }
      if (maprisma_on_hyprland()) {
        g_autofree gchar* addr = nullptr;
        if (hyprctl_find_client(&addr, nullptr, nullptr)) {
          g_autofree gchar* target = g_strdup_printf("address:%s", addr);
          hyprctl_dispatch(is_float ? "setfloating" : "settiled", target);
        }
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "position") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
        fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      const gint x = (gint)fl_value_get_int(fl_value_get_list_value(args, 0));
      const gint y = (gint)fl_value_get_int(fl_value_get_list_value(args, 1));
      if (maprisma_on_hyprland()) {
        if (point_on_any_monitor(x, y)) {
          g_autofree gchar* addr = nullptr;
          if (hyprctl_find_client(&addr, nullptr, nullptr)) {
            g_autofree gchar* cmd_arg = g_strdup_printf("exact %d %d,address:%s", x, y, addr);
            hyprctl_dispatch("movewindowpixel", cmd_arg);
          }
        }
      } else if (g_getenv("WAYLAND_DISPLAY") == nullptr) {
        if (point_on_any_monitor(x, y)) {
          GtkWindow* window = main_window(g_application_get_default());
          if (window != nullptr) gtk_window_move(window, x, y);
        }
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "topmost") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      const gboolean topmost = fl_value_get_bool(args);
      self->topmost = topmost;
      GtkWindow* window = main_window(g_application_get_default());
      if (maprisma_on_hyprland()) {
        g_autofree gchar* addr = nullptr;
        gboolean pinned = FALSE;
        gboolean floating = FALSE;
        if (hyprctl_find_client(&addr, &pinned, &floating)) {
          g_autofree gchar* target = g_strdup_printf("address:%s", addr);
          if (topmost && !floating) {
            hyprctl_dispatch("setfloating", target);
          }
          if (pinned != topmost) {
            hyprctl_dispatch("pin", target);
          }
        }
      } else if (window != nullptr) {
        gtk_window_set_keep_above(window, topmost);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "geometry") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    g_autoptr(FlValue) geometry = window != nullptr ? maprisma_window_geometry(window) : fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(geometry));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static gboolean delete_event_cb(GtkWidget* widget, GdkEvent* event, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->closing) {
    self->closing = FALSE;
    if (self->busy) {
      gtk_widget_hide(widget);
      return TRUE;
    }
    return FALSE;
  }
  if (self->guard && self->window_channel != nullptr) {
    // Let Dart flush saved window size and decide whether to hide (while playing) or quit.
    fl_method_channel_invoke_method(self->window_channel, "close-request", nullptr, nullptr, nullptr, nullptr);
    return TRUE;
  }
  if (self->busy) {
    gtk_widget_hide(widget);
    return TRUE;
  }
  return FALSE;
}

static gchar* pid_file_path() {
  const gchar* runtime = g_getenv("XDG_RUNTIME_DIR");
  if (runtime == nullptr || runtime[0] != '/') return nullptr;
  return g_build_filename(runtime, "maprisma-radio", "window.pid", nullptr);
}

static guint64 own_start_time() {
  g_autofree gchar* stat = nullptr;
  if (!g_file_get_contents("/proc/self/stat", &stat, nullptr, nullptr)) return 0;
  const gchar* rest = strrchr(stat, ')');
  if (rest == nullptr) return 0;
  g_auto(GStrv) fields = g_strsplit_set(rest + 1, " \n", -1);
  gint n = 0;
  for (gchar** f = fields; *f != nullptr; f++) {
    if (**f == '\0') continue;
    if (n++ == 19) return g_ascii_strtoull(*f, nullptr, 10);
  }
  return 0;
}

static void window_mapped_cb(GtkWidget* widget, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self != nullptr && GTK_IS_WINDOW(widget)) {
    self->mapped_floating = self->floating;
    apply_wayland_app_id(GTK_WINDOW(widget),
                         self->floating ? kWidgetAppId : APPLICATION_ID);
    schedule_hypr_sync(self);
  }
  g_autofree gchar* path = pid_file_path();
  guint64 start = own_start_time();
  if (path == nullptr || start == 0) return;
  g_autofree gchar* dir = g_path_get_dirname(path);
  if (g_mkdir_with_parents(dir, 0700) != 0) return;
  g_autofree gchar* line = g_strdup_printf("%d %" G_GUINT64_FORMAT "\n", (int)getpid(), start);
  g_file_set_contents(path, line, -1, nullptr);
}

static void window_unmapped_cb(GtkWidget* widget, gpointer user_data) {
  g_autofree gchar* path = pid_file_path();
  if (path != nullptr) g_unlink(path);
}

static void first_frame_cb(MyApplication* self, FlView* view) {
  self->starting = FALSE;
  if (self->hide_on_first_frame) {
    self->hide_on_first_frame = FALSE;
    return;
  }
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* existing = main_window(application);
  if (existing != nullptr && self->starting) {
    self->hide_on_first_frame = FALSE;
    return;
  }
  if (existing != nullptr) {
    show_main_window(existing);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->starting = TRUE;
  self->hide_on_first_frame = FALSE;

  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(GTK_WIDGET(window)));
  if (rgba_visual != nullptr) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }

  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  gtk_widget_show(GTK_WIDGET(header_bar));
  gtk_header_bar_set_title(header_bar, "Maprisma Radio");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  gtk_window_set_title(window, "Maprisma Radio");
  gtk_window_set_resizable(window, TRUE);
  if (self->floating) {
    self->min_width = 300;
    self->min_height = 110;
    gtk_window_set_default_size(window, 380, 520);
  } else {
    gtk_window_set_default_size(window, 1240, 780);
  }

  // Enforce a sensible minimum size without any upper bound so the window resizes freely.
  GdkGeometry hints = {};
  hints.min_width = self->min_width;
  hints.min_height = self->min_height;
  gtk_window_set_geometry_hints(window, nullptr, &hints, GDK_HINT_MIN_SIZE);

  g_signal_connect(window, "delete-event", G_CALLBACK(delete_event_cb), self);
  g_signal_connect(window, "map", G_CALLBACK(window_mapped_cb), self);
  g_signal_connect(window, "unmap", G_CALLBACK(window_unmapped_cb), nullptr);
  gtk_window_set_icon_name(window, APPLICATION_ID);
  gtk_widget_realize(GTK_WIDGET(window));
  apply_wayland_app_id(window, self->floating ? kWidgetAppId : APPLICATION_ID);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#000000");
  if (rgba_visual != nullptr) background_color.alpha = 0;
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb), self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "maprisma-radio/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel, window_call_cb, self,
                                            nullptr);
  self->mpris = mpris_bridge_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), application);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  gboolean toggle = FALSE;
  gboolean force_widget = FALSE;
  gboolean force_full = FALSE;
  g_autofree gchar* control = nullptr;
  g_autoptr(GPtrArray) words = g_ptr_array_new_with_free_func(g_free);
  for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
    if (g_strcmp0(*arg, "--toggle") == 0) {
      toggle = TRUE;
    } else if (g_strcmp0(*arg, "--widget") == 0) {
      force_widget = TRUE;
      force_full = FALSE;
      g_ptr_array_add(words, g_strdup(*arg));
    } else if (g_strcmp0(*arg, "--full") == 0) {
      force_full = TRUE;
      force_widget = FALSE;
      g_ptr_array_add(words, g_strdup(*arg));
    } else if (g_strcmp0(*arg, "--view") == 0 && *(arg + 1) != nullptr) {
      const gchar* v = *(arg + 1);
      if (g_strcmp0(v, "widget") == 0 || g_strcmp0(v, "small") == 0) {
        force_widget = TRUE;
        force_full = FALSE;
      } else if (g_strcmp0(v, "full") == 0) {
        force_full = TRUE;
        force_widget = FALSE;
      }
      g_ptr_array_add(words, g_strdup("--view"));
      g_ptr_array_add(words, g_strdup(v));
      arg++;
    } else if (g_strcmp0(*arg, "--control") == 0 && *(arg + 1) != nullptr) {
      g_free(control);
      control = g_strdup(*(arg + 1));
      g_ptr_array_add(words, g_strdup("--control"));
      g_ptr_array_add(words, g_strdup(*(arg + 1)));
      arg++;
    } else {
      g_ptr_array_add(words, g_strdup(*arg));
    }
  }
  g_ptr_array_add(words, nullptr);
  self->dart_entrypoint_arguments = g_strdupv((gchar**)words->pdata);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  if (g_application_get_is_remote(application)) {
    if (control != nullptr) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "control",
                                     g_variant_new_string(control));
    } else if (toggle && force_widget) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "toggle-widget", nullptr);
    } else if (toggle) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "toggle", nullptr);
    } else if (g_strv_length(self->dart_entrypoint_arguments) > 0) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "open",
                                     g_variant_new_strv(self->dart_entrypoint_arguments, -1));
    } else {
      g_application_activate(application);
    }
    *exit_status = 0;
    return TRUE;
  }

  // Cold start with --control: pause/stop exits immediately without opening a window;
  // play starts silently hidden in the background and plays the saved last station;
  // run-scheduled (from maprisma-radio-schedule.service) starts hidden too and runs the
  // schedule dispatcher (the app quits again at once when nothing is due). This process
  // stays in the foreground, so it lives inside the systemd service.
  if (control != nullptr) {
    const gboolean allowed_cold =
        g_strcmp0(control, "play") == 0 ||
        g_strcmp0(control, "run-scheduled") == 0 ||
        g_str_has_prefix(control, "play-fav:") ||
        g_str_has_prefix(control, "play-podcast:");
    if (!allowed_cold) {
      *exit_status = 0;
      return TRUE;
    }
    g_application_activate(application);
    // Set AFTER activate() because activate() resets hide_on_first_frame to FALSE.
    self->hide_on_first_frame = TRUE;
    *exit_status = 0;
    return TRUE;
  }

  self->floating = !force_full && (force_widget || settings_default_view_is_floating());
  if (self->floating) ensure_cosmic_widget_floating_rule();
  g_set_prgname(self->floating ? kWidgetAppId : APPLICATION_ID);
  g_application_activate(application);
  *exit_status = 0;
  return TRUE;
}

static void toggle_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  GApplication* application = G_APPLICATION(user_data);
  MyApplication* self = MY_APPLICATION(user_data);
  GtkWindow* window = main_window(application);
  if (window != nullptr && self->starting) {
    self->hide_on_first_frame = !self->hide_on_first_frame;
    return;
  }
  if (window != nullptr && gtk_widget_get_visible(GTK_WIDGET(window))) {
    gtk_widget_hide(GTK_WIDGET(window));
    return;
  }
  g_application_activate(application);
}

static void toggle_widget_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  GApplication* application = G_APPLICATION(user_data);
  MyApplication* self = MY_APPLICATION(user_data);
  GtkWindow* window = main_window(application);
  if (window != nullptr && self->starting) {
    self->floating = TRUE;
    ensure_cosmic_widget_floating_rule();
    apply_wayland_app_id(window, kWidgetAppId);
    if (self->window_channel != nullptr) {
      g_autoptr(FlValue) list = fl_value_new_list();
      fl_value_append_take(list, fl_value_new_string("--widget"));
      fl_method_channel_invoke_method(self->window_channel, "open", list, nullptr, nullptr, nullptr);
    }
    self->hide_on_first_frame = !self->hide_on_first_frame;
    return;
  }
  if (window != nullptr && gtk_widget_get_visible(GTK_WIDGET(window))) {
    gtk_widget_hide(GTK_WIDGET(window));
    return;
  }
  self->floating = TRUE;
  ensure_cosmic_widget_floating_rule();
  apply_wayland_app_id(window, kWidgetAppId);
  g_application_activate(application);
  if (self->window_channel != nullptr) {
    g_autoptr(FlValue) list = fl_value_new_list();
    fl_value_append_take(list, fl_value_new_string("--widget"));
    fl_method_channel_invoke_method(self->window_channel, "open", list, nullptr, nullptr, nullptr);
  }
}

static void open_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlValue) list = fl_value_new_list();
  gboolean want_widget = FALSE;
  gboolean want_full = FALSE;
  if (parameter != nullptr) {
    gsize n = 0;
    g_autofree const gchar** strv = g_variant_get_strv(parameter, &n);
    for (gsize i = 0; i < n; i++) {
      const gchar* arg = strv[i];
      if (g_strcmp0(arg, "--widget") == 0) {
        want_widget = TRUE;
        want_full = FALSE;
      } else if (g_strcmp0(arg, "--full") == 0) {
        want_full = TRUE;
        want_widget = FALSE;
      } else if (g_strcmp0(arg, "--view") == 0 && i + 1 < n) {
        const gchar* v = strv[i + 1];
        if (g_strcmp0(v, "widget") == 0 || g_strcmp0(v, "small") == 0) {
          want_widget = TRUE;
          want_full = FALSE;
        } else if (g_strcmp0(v, "full") == 0) {
          want_full = TRUE;
          want_widget = FALSE;
        }
      } else if (g_strcmp0(arg, "--page") == 0 && i + 1 < n) {
        const gchar* p = strv[i + 1];
        if (g_strcmp0(p, "settings") == 0 || g_strcmp0(p, "schedule") == 0) {
          want_full = TRUE;
          want_widget = FALSE;
        }
      }
      fl_value_append_take(list, fl_value_new_string(arg));
    }
  }
  GtkWindow* existing = main_window(G_APPLICATION(self));
  if (want_widget) {
    self->floating = TRUE;
    ensure_cosmic_widget_floating_rule();
    apply_wayland_app_id(existing, kWidgetAppId);
  } else if (want_full) {
    self->floating = FALSE;
    apply_wayland_app_id(existing, APPLICATION_ID);
  }
  g_application_activate(G_APPLICATION(self));
  if (self->window_channel == nullptr || parameter == nullptr) return;
  fl_method_channel_invoke_method(self->window_channel, "open", list, nullptr, nullptr, nullptr);
}

// Background playback command from the bar icon menu: never maps/raises the window.
static void control_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->window_channel == nullptr || parameter == nullptr) return;
  const gchar* cmd = g_variant_get_string(parameter, nullptr);
  if (cmd == nullptr || *cmd == '\0') return;
  g_autoptr(FlValue) val = fl_value_new_string(cmd);
  fl_method_channel_invoke_method(self->window_channel, "control", val, nullptr, nullptr, nullptr);
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_autoptr(GSimpleAction) toggle = g_simple_action_new("toggle", nullptr);
  g_signal_connect(toggle, "activate", G_CALLBACK(toggle_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(toggle));
  g_autoptr(GSimpleAction) toggle_widget = g_simple_action_new("toggle-widget", nullptr);
  g_signal_connect(toggle_widget, "activate", G_CALLBACK(toggle_widget_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(toggle_widget));
  g_autoptr(GSimpleAction) open = g_simple_action_new("open", G_VARIANT_TYPE_STRING_ARRAY);
  g_signal_connect(open, "activate", G_CALLBACK(open_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(open));
  g_autoptr(GSimpleAction) control = g_simple_action_new("control", G_VARIANT_TYPE_STRING);
  g_signal_connect(control, "activate", G_CALLBACK(control_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(control));
}

static void my_application_shutdown(GApplication* application) {
  window_unmapped_cb(nullptr, nullptr);
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->hypr_sync_timer != 0) {
    g_source_remove(self->hypr_sync_timer);
    self->hypr_sync_timer = 0;
  }
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_pointer(&self->mpris, mpris_bridge_free);
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->floating = FALSE;
  self->mapped_floating = FALSE;
  self->topmost = FALSE;
  self->hypr_sync_timer = 0;
  self->hypr_sync_tries = 0;
  self->min_width = kMinWidth;
  self->min_height = kMinHeight;
}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
