// The OpenCV bindings (opencv_core / dartcv4) look their native symbols up
// with dlsym at run time. Nothing references the DartCvIOS framework at link
// time, so the linker would drop it and every OpenCV call would fail with
// "symbol not found". This reference makes the plugin link the framework,
// which loads it together with the plugin.

extern void *std_VecUChar_new(int length);

__attribute__((used, visibility("default")))
void *dataspike_keep_opencv_linked(void) {
  return (void *)&std_VecUChar_new;
}
