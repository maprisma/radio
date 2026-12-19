#include "mpris.h"

#include <gio/gio.h>
#include <math.h>
#include <string.h>

static constexpr const char* kMprisBusName = "org.mpris.MediaPlayer2.MaprismaRadio";
static constexpr const char* kMprisPath = "/org/mpris/MediaPlayer2";
static constexpr const char* kIfaceRoot = "org.mpris.MediaPlayer2";
static constexpr const char* kIfacePlayer = "org.mpris.MediaPlayer2.Player";
static constexpr const char* kIfaceProps = "org.freedesktop.DBus.Properties";

static const gchar kIntrospectionXml[] =
    "<node>"
    "  <interface name='org.mpris.MediaPlayer2'>"
    "    <method name='Raise'/>"
    "    <method name='Quit'/>"
    "    <property name='CanQuit' type='b' access='read'/>"
    "    <property name='CanRaise' type='b' access='read'/>"
    "    <property name='HasTrackList' type='b' access='read'/>"
    "    <property name='Identity' type='s' access='read'/>"
    "    <property name='DesktopEntry' type='s' access='read'/>"
    "    <property name='SupportedUriSchemes' type='as' access='read'/>"
    "    <property name='SupportedMimeTypes' type='as' access='read'/>"
    "  </interface>"
    "  <interface name='org.mpris.MediaPlayer2.Player'>"
    "    <method name='Next'/>"
    "    <method name='Previous'/>"
    "    <method name='Pause'/>"
    "    <method name='PlayPause'/>"
    "    <method name='Stop'/>"
    "    <method name='Play'/>"
    "    <property name='PlaybackStatus' type='s' access='read'/>"
    "    <property name='Metadata' type='a{sv}' access='read'/>"
    "    <property name='Volume' type='d' access='readwrite'/>"
    "    <property name='CanGoNext' type='b' access='read'/>"
    "    <property name='CanGoPrevious' type='b' access='read'/>"
    "    <property name='CanPlay' type='b' access='read'/>"
    "    <property name='CanPause' type='b' access='read'/>"
    "    <property name='CanSeek' type='b' access='read'/>"
    "    <property name='CanControl' type='b' access='read'/>"
    "  </interface>"
    "</node>";

struct _MprisBridge {
  GApplication* app;
  FlMethodChannel* channel;
  GDBusConnection* conn;
  GDBusNodeInfo* node_info;
  guint owner_id;
  guint reg_root_id;
  guint reg_player_id;
  gchar* status;
  gchar* track_id;
  gchar* title;
  gchar* artist;
  gchar* album;
  gdouble volume;
  gboolean can_go_next;
  gboolean can_go_previous;
};

static GVariant* build_metadata_variant(MprisBridge* self) {
  GVariantBuilder b;
  g_variant_builder_init(&b, G_VARIANT_TYPE("a{sv}"));
  const gchar* tid = (self->track_id && *self->track_id)
                         ? self->track_id
                         : "/org/mpris/MediaPlayer2/TrackList/NoTrack";
  g_variant_builder_add(&b, "{sv}", "mpris:trackid", g_variant_new_object_path(tid));
  if (self->title && *self->title) {
    g_variant_builder_add(&b, "{sv}", "xesam:title", g_variant_new_string(self->title));
  }
  if (self->artist && *self->artist) {
    const gchar* artists[] = {self->artist, nullptr};
    g_variant_builder_add(&b, "{sv}", "xesam:artist", g_variant_new_strv(artists, -1));
  }
  if (self->album && *self->album) {
    g_variant_builder_add(&b, "{sv}", "xesam:album", g_variant_new_string(self->album));
  }
  return g_variant_builder_end(&b);
}

static void handle_method_call(GDBusConnection*, const gchar*,
                               const gchar*, const gchar* iface_name,
                               const gchar* method_name, GVariant*,
                               GDBusMethodInvocation* invocation, gpointer user_data) {
  MprisBridge* self = static_cast<MprisBridge*>(user_data);
  if (g_strcmp0(iface_name, kIfaceRoot) == 0) {
    if (g_strcmp0(method_name, "Raise") == 0) {
      if (self->app != nullptr) g_application_activate(self->app);
    } else if (g_strcmp0(method_name, "Quit") == 0) {
      if (self->channel != nullptr) {
        fl_method_channel_invoke_method(self->channel, "quit", nullptr, nullptr, nullptr, nullptr);
      }
    }
  } else if (g_strcmp0(iface_name, kIfacePlayer) == 0 && self->channel != nullptr) {
    const gchar* cmd = nullptr;
    if (g_strcmp0(method_name, "Play") == 0) cmd = "play";
    else if (g_strcmp0(method_name, "Pause") == 0) cmd = "pause";
    else if (g_strcmp0(method_name, "PlayPause") == 0) cmd = "playPause";
    else if (g_strcmp0(method_name, "Stop") == 0) cmd = "stop";
    else if (g_strcmp0(method_name, "Next") == 0) cmd = "next";
    else if (g_strcmp0(method_name, "Previous") == 0) cmd = "previous";
    if (cmd != nullptr) {
      fl_method_channel_invoke_method(self->channel, cmd, nullptr, nullptr, nullptr, nullptr);
    }
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static GVariant* handle_get_property(GDBusConnection*, const gchar*,
                                     const gchar*, const gchar* iface_name,
                                     const gchar* prop_name, GError**,
                                     gpointer user_data) {
  MprisBridge* self = static_cast<MprisBridge*>(user_data);
  if (g_strcmp0(iface_name, kIfaceRoot) == 0) {
    if (g_strcmp0(prop_name, "CanQuit") == 0 || g_strcmp0(prop_name, "CanRaise") == 0)
      return g_variant_new_boolean(TRUE);
    if (g_strcmp0(prop_name, "HasTrackList") == 0) return g_variant_new_boolean(FALSE);
    if (g_strcmp0(prop_name, "Identity") == 0) return g_variant_new_string("Maprisma Radio");
    if (g_strcmp0(prop_name, "DesktopEntry") == 0) return g_variant_new_string(APPLICATION_ID);
    if (g_strcmp0(prop_name, "SupportedUriSchemes") == 0) {
      const gchar* schemes[] = {"http", "https", nullptr};
      return g_variant_new_strv(schemes, -1);
    }
    if (g_strcmp0(prop_name, "SupportedMimeTypes") == 0) {
      const gchar* mimes[] = {"audio/mpeg", "audio/aac", "audio/ogg", nullptr};
      return g_variant_new_strv(mimes, -1);
    }
  } else if (g_strcmp0(iface_name, kIfacePlayer) == 0) {
    if (g_strcmp0(prop_name, "PlaybackStatus") == 0)
      return g_variant_new_string(self->status ? self->status : "Stopped");
    if (g_strcmp0(prop_name, "Metadata") == 0) return build_metadata_variant(self);
    if (g_strcmp0(prop_name, "Volume") == 0) return g_variant_new_double(self->volume);
    if (g_strcmp0(prop_name, "CanGoNext") == 0) {
      return g_variant_new_boolean(self->can_go_next);
    }
    if (g_strcmp0(prop_name, "CanGoPrevious") == 0) {
      return g_variant_new_boolean(self->can_go_previous);
    }
    if (g_strcmp0(prop_name, "CanPlay") == 0 || g_strcmp0(prop_name, "CanPause") == 0 ||
        g_strcmp0(prop_name, "CanControl") == 0) {
      return g_variant_new_boolean(TRUE);
    }
    if (g_strcmp0(prop_name, "CanSeek") == 0) return g_variant_new_boolean(FALSE);
  }
  return nullptr;
}

static gboolean handle_set_property(GDBusConnection*, const gchar*,
                                    const gchar*, const gchar* iface_name,
                                    const gchar* prop_name, GVariant* value, GError**,
                                    gpointer user_data) {
  MprisBridge* self = static_cast<MprisBridge*>(user_data);
  if (g_strcmp0(iface_name, kIfacePlayer) == 0 && g_strcmp0(prop_name, "Volume") == 0 &&
      self->channel != nullptr) {
    gdouble v = g_variant_get_double(value);
    if (!isfinite(v)) v = 0.0;
    if (v < 0.0) v = 0.0;
    if (v > 1.0) v = 1.0;
    self->volume = v;
    g_autoptr(FlValue) arg = fl_value_new_float(v * 100.0);
    fl_method_channel_invoke_method(self->channel, "volume", arg, nullptr, nullptr, nullptr);
    return TRUE;
  }
  return FALSE;
}

static const GDBusInterfaceVTable kVtable = {
    handle_method_call,
    handle_get_property,
    handle_set_property,
    {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr},
};

static const gchar* map_str(FlValue* map, const char* key) {
  FlValue* v = fl_value_lookup_string(map, key);
  if (v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_STRING) {
    return fl_value_get_string(v);
  }
  return "";
}

static void on_dart_call(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  MprisBridge* self = static_cast<MprisBridge*>(user_data);
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(name, "update") == 0 && args != nullptr &&
      fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    const gchar* new_status = map_str(args, "status");
    const gchar* new_tid = map_str(args, "trackId");
    const gchar* new_title = map_str(args, "title");
    const gchar* new_artist = map_str(args, "artist");
    const gchar* new_album = map_str(args, "album");
    gdouble new_vol = self->volume;
    FlValue* vv = fl_value_lookup_string(args, "volume");
    if (vv != nullptr && fl_value_get_type(vv) == FL_VALUE_TYPE_FLOAT) {
      new_vol = fl_value_get_float(vv);
    }
    gboolean new_can_next = self->can_go_next;
    FlValue* cgn = fl_value_lookup_string(args, "canGoNext");
    if (cgn != nullptr && fl_value_get_type(cgn) == FL_VALUE_TYPE_BOOL) {
      new_can_next = fl_value_get_bool(cgn);
    }
    gboolean new_can_prev = self->can_go_previous;
    FlValue* cgp = fl_value_lookup_string(args, "canGoPrevious");
    if (cgp != nullptr && fl_value_get_type(cgp) == FL_VALUE_TYPE_BOOL) {
      new_can_prev = fl_value_get_bool(cgp);
    }

    gboolean status_changed = g_strcmp0(self->status, new_status) != 0;
    gboolean meta_changed = g_strcmp0(self->track_id, new_tid) != 0 ||
                            g_strcmp0(self->title, new_title) != 0 ||
                            g_strcmp0(self->artist, new_artist) != 0 ||
                            g_strcmp0(self->album, new_album) != 0;
    gboolean vol_changed = fabs(self->volume - new_vol) >= 0.005;
    gboolean can_next_changed = self->can_go_next != new_can_next;
    gboolean can_prev_changed = self->can_go_previous != new_can_prev;

    g_free(self->status);
    self->status = g_strdup(*new_status ? new_status : "Stopped");
    g_free(self->track_id);
    self->track_id = g_strdup(new_tid);
    g_free(self->title);
    self->title = g_strdup(new_title);
    g_free(self->artist);
    self->artist = g_strdup(new_artist);
    g_free(self->album);
    self->album = g_strdup(new_album);
    self->volume = new_vol;
    self->can_go_next = new_can_next;
    self->can_go_previous = new_can_prev;

    if (self->conn != nullptr && (status_changed || meta_changed || vol_changed ||
                                  can_next_changed || can_prev_changed)) {
      GVariantBuilder changed;
      g_variant_builder_init(&changed, G_VARIANT_TYPE("a{sv}"));
      if (status_changed) {
        g_variant_builder_add(&changed, "{sv}", "PlaybackStatus",
                              g_variant_new_string(self->status));
      }
      if (meta_changed) {
        g_variant_builder_add(&changed, "{sv}", "Metadata", build_metadata_variant(self));
      }
      if (vol_changed) {
        g_variant_builder_add(&changed, "{sv}", "Volume", g_variant_new_double(self->volume));
      }
      if (can_next_changed) {
        g_variant_builder_add(&changed, "{sv}", "CanGoNext",
                              g_variant_new_boolean(self->can_go_next));
      }
      if (can_prev_changed) {
        g_variant_builder_add(&changed, "{sv}", "CanGoPrevious",
                              g_variant_new_boolean(self->can_go_previous));
      }
      GVariantBuilder invalidated;
      g_variant_builder_init(&invalidated, G_VARIANT_TYPE("as"));
      g_dbus_connection_emit_signal(
          self->conn, nullptr, kMprisPath, kIfaceProps, "PropertiesChanged",
          g_variant_new("(sa{sv}as)", kIfacePlayer, &changed, &invalidated), nullptr);
    }
    g_autoptr(FlMethodResponse) resp = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    fl_method_call_respond(call, resp, nullptr);
    return;
  }
  g_autoptr(FlMethodResponse) resp = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  fl_method_call_respond(call, resp, nullptr);
}

MprisBridge* mpris_bridge_new(FlBinaryMessenger* messenger, GApplication* app) {
  MprisBridge* self = g_new0(MprisBridge, 1);
  self->app = app;
  self->status = g_strdup("Stopped");
  self->track_id = g_strdup("/org/mpris/MediaPlayer2/TrackList/NoTrack");
  self->title = g_strdup("");
  self->artist = g_strdup("");
  self->album = g_strdup("");
  self->volume = 0.8;
  self->can_go_next = TRUE;
  self->can_go_previous = TRUE;

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(messenger, "com.maprisma.radio/mpris",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, on_dart_call, self, nullptr);

  GError* err = nullptr;
  self->node_info = g_dbus_node_info_new_for_xml(kIntrospectionXml, &err);
  if (err != nullptr) {
    g_clear_error(&err);
    return self;
  }
  self->conn = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &err);
  if (err != nullptr || self->conn == nullptr) {
    g_clear_error(&err);
    return self;
  }
  self->reg_root_id = g_dbus_connection_register_object(
      self->conn, kMprisPath, self->node_info->interfaces[0], &kVtable, self, nullptr, nullptr);
  self->reg_player_id = g_dbus_connection_register_object(
      self->conn, kMprisPath, self->node_info->interfaces[1], &kVtable, self, nullptr, nullptr);
  self->owner_id = g_bus_own_name_on_connection(self->conn, kMprisBusName,
                                                G_BUS_NAME_OWNER_FLAGS_NONE, nullptr, nullptr,
                                                nullptr, nullptr);
  return self;
}

void mpris_bridge_free(MprisBridge* self) {
  if (self == nullptr) return;
  if (self->conn != nullptr) {
    if (self->owner_id != 0) g_bus_unown_name(self->owner_id);
    if (self->reg_root_id != 0) g_dbus_connection_unregister_object(self->conn, self->reg_root_id);
    if (self->reg_player_id != 0) {
      g_dbus_connection_unregister_object(self->conn, self->reg_player_id);
    }
    g_clear_object(&self->conn);
  }
  if (self->node_info != nullptr) {
    g_dbus_node_info_unref(self->node_info);
    self->node_info = nullptr;
  }
  g_clear_object(&self->channel);
  g_free(self->status);
  g_free(self->track_id);
  g_free(self->title);
  g_free(self->artist);
  g_free(self->album);
  g_free(self);
}
