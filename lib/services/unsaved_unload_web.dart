// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;

// The standard Flutter Navigator owns the landing entry and one Back
// interceptor. A fresh tab with only those two has nowhere to return to.
bool get canLeaveRootEditor => html.window.history.length > 2;

void Function() listenForUnsavedUnload(bool Function() hasChanges) {
  final subscription = html.window.onBeforeUnload.listen((event) {
    if (!hasChanges()) return;
    event.preventDefault();
    (event as html.BeforeUnloadEvent).returnValue = '';
  });
  return () => subscription.cancel();
}
