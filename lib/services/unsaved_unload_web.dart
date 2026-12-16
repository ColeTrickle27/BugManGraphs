// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

bool get canLeaveRootEditor {
  // Flutter owns the landing entry and one Back interceptor. A fresh tab
  // can also retain its initial about:blank as a third history entry.
  final length = html.window.history.length;
  if (length <= 2) return false;
  if (length > 3 || html.document.referrer.isNotEmpty) return true;

  // Same-origin history still identifies a real predecessor with no referrer.
  // Older browsers without the Navigation API keep their normal Back action.
  final index = globalContext
      .getProperty<JSObject?>('navigation'.toJS)
      ?.getProperty<JSObject?>('currentEntry'.toJS)
      ?.getProperty<JSNumber?>('index'.toJS)
      ?.toDartInt;
  return index == null || index > 1;
}

void Function() listenForUnsavedUnload(bool Function() hasChanges) {
  final subscription = html.window.onBeforeUnload.listen((event) {
    if (!hasChanges()) return;
    event.preventDefault();
    (event as html.BeforeUnloadEvent).returnValue = '';
  });
  return () => subscription.cancel();
}
