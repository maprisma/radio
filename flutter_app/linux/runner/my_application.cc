#include "my_application.h"

#include "desktop_session.h"
#include "mpris.h"

#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>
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
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static GtkWindow* main_window(GApplication* application) {
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  return windows == nullptr ? nullptr : GTK_WINDOW(windows->data);
}

static GdkMonitor* size_monitor(GtkWindow* window) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window != nullptr && gtk_widget_get_mapped(GTK_WIDGET(window))) {
    GdkMonitor* at = gdk_display_get_monitor_at_window(display, gdk_window);
    if (at != nullptr) return at;
  }
  GdkMonitor* best = nullptr;
  gint best_area = 0;
  for (gint i = 0; i < gdk_display_get_n_monitors(display); i++) {
    GdkMonitor* monitor = gdk_display_get_monitor(display, i);
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    if (area.width * area.height > best_area) {
      best = monitor;
      best_area = area.width * area.height;
    }
  }
  return best;
}

// Smallest window the Flutter layout supports without cut-off or overflowing
// controls: 600x480 for the Flutter view, plus room for the GTK header bar
// (tiling window managers may still give the window less).
static constexpr gint kMinWidth = 600;
static constexpr gint kMinHeight = 540;

static void resize_clamped(GtkWindow* window, gint width, gint height) {
  GdkMonitor* monitor = size_monitor(window);
  if (monitor != nullptr) {
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    if (area.width > 0) width = MIN(width, area.width);
    if (area.height > 0) height = MIN(height, area.height);
  }
  gtk_window_resize(window, MAX(width, kMinWidth), MAX(height, kMinHeight));
}

static FlValue* window_geometry(GtkWindow* window) {
  gint width = 0, height = 0;
  gtk_window_get_size(window, &width, &height);
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  GdkWindowState state = gdk_window != nullptr ? gdk_window_get_state(gdk_window) : (GdkWindowState)0;
  GdkWindowState tiled = (GdkWindowState)(GDK_WINDOW_STATE_TILED | GDK_WINDOW_STATE_TOP_TILED |
      GDK_WINDOW_STATE_RIGHT_TILED | GDK_WINDOW_STATE_BOTTOM_TILED | GDK_WINDOW_STATE_LEFT_TILED);
  GdkWindowState busy = (GdkWindowState)(GDK_WINDOW_STATE_FULLSCREEN |
      (maprisma_on_hyprland() ? 0 : (GDK_WINDOW_STATE_MAXIMIZED | tiled)));
  gboolean free = gtk_widget_get_visible(GTK_WIDGET(window)) && (state & busy) == 0;
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "width", fl_value_new_int(width));
  fl_value_set_string_take(map, "height", fl_value_new_int(height));
  fl_value_set_string_take(map, "free", fl_value_new_bool(free));
  return map;
}

static const gchar* hex_arg(FlValue* map, const gchar* key) {
  FlValue* v = fl_value_lookup_string(map, key);
  if (v == nullptr || fl_value_get_type(v) != FL_VALUE_TYPE_STRING) return nullptr;
  const gchar* s = fl_value_get_string(v);
  if (strlen(s) != 7 || s[0] != '#') return nullptr;
  for (int i = 1; i < 7; i++) {
    if (!g_ascii_isxdigit(s[i])) return nullptr;
  }
  return s;
}

static void set_header_colors(const gchar* bg, const gchar* fg, const gchar* border) {
  static GtkCssProvider* provider = nullptr;
  GdkScreen* screen = gdk_screen_get_default();
  if (screen == nullptr) return;
  if (provider == nullptr) {
    provider = gtk_css_provider_new();
    gtk_style_context_add_provider_for_screen(screen, GTK_STYLE_PROVIDER(provider),
                                              GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  }
  g_autofree gchar* css = g_strdup_printf(
      "headerbar, headerbar:backdrop, .titlebar, .titlebar:backdrop {"
      " background: %s; background-image: none; color: %s;"
      " border-color: %s; box-shadow: none; }"
      " headerbar .title, headerbar button, headerbar button image {"
      " color: %s; }"
      " headerbar:backdrop .title, headerbar:backdrop button { color: alpha(%s, 0.7); }",
      bg, fg, border, fg, fg);
  gtk_css_provider_load_from_data(provider, css, -1, nullptr);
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
      const gchar* bg = hex_arg(args, "background");
      const gchar* fg = hex_arg(args, "foreground");
      const gchar* border = hex_arg(args, "border");
      if (bg != nullptr && fg != nullptr) set_header_colors(bg, fg, border != nullptr ? border : bg);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "hide") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_widget_hide(GTK_WIDGET(window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "size") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
        fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      resize_clamped(window, (gint)fl_value_get_int(fl_value_get_list_value(args, 0)),
                     (gint)fl_value_get_int(fl_value_get_list_value(args, 1)));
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
  } else if (g_strcmp0(name, "geometry") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    g_autoptr(FlValue) geometry = window != nullptr ? window_geometry(window) : fl_value_new_null();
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
    gtk_widget_show(GTK_WIDGET(existing));
    gtk_window_present(existing);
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
  gtk_window_set_default_size(window, 1240, 780);

  // Enforce a sensible minimum size without any upper bound so the window resizes freely.
  GdkGeometry hints = {};
  hints.min_width = kMinWidth;
  hints.min_height = kMinHeight;
  gtk_window_set_geometry_hints(window, nullptr, &hints, GDK_HINT_MIN_SIZE);

  g_signal_connect(window, "delete-event", G_CALLBACK(delete_event_cb), self);
  g_signal_connect(window, "map", G_CALLBACK(window_mapped_cb), nullptr);
  g_signal_connect(window, "unmap", G_CALLBACK(window_unmapped_cb), nullptr);
  gtk_window_set_icon_name(window, APPLICATION_ID);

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
  g_autofree gchar* control = nullptr;
  g_autoptr(GPtrArray) words = g_ptr_array_new_with_free_func(g_free);
  for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
    if (g_strcmp0(*arg, "--toggle") == 0) {
      toggle = TRUE;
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
    if (g_strcmp0(control, "play") != 0 && g_strcmp0(control, "run-scheduled") != 0) {
      *exit_status = 0;
      return TRUE;
    }
    g_application_activate(application);
    // Set AFTER activate() because activate() resets hide_on_first_frame to FALSE.
    self->hide_on_first_frame = TRUE;
    *exit_status = 0;
    return TRUE;
  }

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

static void open_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_application_activate(G_APPLICATION(self));
  if (self->window_channel == nullptr || parameter == nullptr) return;
  g_autoptr(FlValue) list = fl_value_new_list();
  gsize n = 0;
  g_autofree const gchar** strv = g_variant_get_strv(parameter, &n);
  for (gsize i = 0; i < n; i++) fl_value_append_take(list, fl_value_new_string(strv[i]));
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

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
