# The Windows GTK SDK has GtkVideo but omits its media module. Build the
# matching GTK backend with a CPU sink because this SDK has no GstGL.
pkg_check_modules(PLAYER REQUIRED IMPORTED_TARGET gtk4 gstreamer-player-1.0)
fetch("https://download.gnome.org/sources/gtk/4.14/gtk-4.14.5.tar.xz"
  5547f2b9f006b133993e070b87c17804e051efda3913feaca1108fa2be41e24d gtk)
set(gtk_source "${CMAKE_BINARY_DIR}/gtk/gtk-4.14.5")
set(media_dir "${gtk_source}/modules/media")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/config.h" "")
file(READ "${media_dir}/gtkgstpaintable.c" paintable)
string(REPLACE "#include \"gtkgstsinkprivate.h\"" "#include \"windows-sink.h\"" paintable "${paintable}")
string(FIND "${paintable}" "  GstElement *sink;" start)
string(FIND "${paintable}" "static void\ngtk_gst_paintable_video_renderer_init" end)
string(SUBSTRING "${paintable}" 0 ${start} before)
string(SUBSTRING "${paintable}" ${end} -1 after)
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/paintable.c"
  "${before}  return vdc_video_sink (self);\n}\n\n${after}")
add_library(media-gstreamer MODULE "${media_dir}/gtkgstmediafile.c" "${CMAKE_CURRENT_BINARY_DIR}/paintable.c")
target_include_directories(media-gstreamer PRIVATE "${CMAKE_CURRENT_BINARY_DIR}" "${CMAKE_CURRENT_SOURCE_DIR}" "${media_dir}")
target_compile_definitions(media-gstreamer PRIVATE GTK_COMPILATION)
target_link_libraries(media-gstreamer PRIVATE PkgConfig::PLAYER PkgConfig::MEDIA)
install(TARGETS media-gstreamer LIBRARY DESTINATION lib/gtk-4.0/4.0.0/media)
install(FILES "${gtk_source}/COPYING" DESTINATION share/sqgi/app/native/licenses RENAME gtk-media)
