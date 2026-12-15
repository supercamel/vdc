# Ooblerg ships the codec libraries separately. Build the matching GStreamer
# plugins against the same GLib and GStreamer as the Windows launcher.
pkg_check_modules(CODECS REQUIRED IMPORTED_TARGET gstreamer-pbutils-1.0 gstreamer-tag-1.0 opus vpx)
foreach(set IN ITEMS base good)
  if(set STREQUAL "base")
    set(codec opus)
    set(hash 282f1cc8065c9b62eb6a0a20fb9e8328f8e5296df2458b7236daa729c41ae769)
  else()
    set(codec vpx)
    set(hash 6e347c72d4b8b2886d890ffe9f6767a9edb02f201588e8c3a572dcd08d9852bd)
  endif()
  set(pkg gst-plugins-${set})
  fetch("https://gstreamer.freedesktop.org/src/${pkg}/${pkg}-1.24.2.tar.xz" "${hash}" "${set}")
  set(tree "${CMAKE_BINARY_DIR}/${set}/${pkg}-1.24.2")
  file(GLOB sources "${tree}/ext/${codec}/*.c")
  add_library(gst${codec} SHARED ${sources})
  target_include_directories(gst${codec} PRIVATE "${tree}/gst-libs" "${tree}/ext/${codec}")
  target_compile_definitions(gst${codec} PRIVATE PACKAGE="${pkg}" VERSION="1.24.2"
    PACKAGE_VERSION="1.24.2" GST_PACKAGE_NAME="${pkg}" GST_PACKAGE_ORIGIN="https://gstreamer.freedesktop.org"
    HAVE_VP8_ENCODER HAVE_VP8_DECODER HAVE_VPX_1_8)
  target_link_libraries(gst${codec} PRIVATE PkgConfig::CODECS PkgConfig::MEDIA)
  install(FILES "${tree}/COPYING" DESTINATION share/sqgi/app/native/licenses RENAME ${pkg})
endforeach()
