import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:http/browser_client.dart';
import 'package:web/web.dart' as web;

import 'bugman_portal_service.dart';
import 'customer_files_service_factory.dart';
import 'graph_repository.dart';
import 'standalone_graph_transfer.dart';

OpenStandaloneGraph? createStandaloneGraphOpener(
    GraphRepository? repository, BugManPortalService portal) {
  if (!isLegacyGraphsPage(Uri.base) ||
      repository == null ||
      !portal.isAvailable) {
    return null;
  }
  final customers = createCustomerFilesService();
  return (graph) async {
    final navigator = web.window.navigator;
    if (!navigator.hasProperty('locks'.toJS).toDart) {
      throw StandaloneGraphIssue.browser;
    }
    // Hold the same-origin lock from the preflight through the read-back so
    // two gallery tabs cannot both see a missing copy and post to /save.
    Object? failure;
    Future<void> transfer(web.Lock lock) async {
      final client = BrowserClient()..withCredentials = true;
      try {
        final url = await StandaloneGraphTransfer(
          repository: repository,
          customers: customers,
          portal: portal,
          client: client,
          digest: _digest,
        ).prepare(graph);
        web.window.location.assign(url.toString());
      } catch (error) {
        failure = error;
      } finally {
        client.close();
      }
    }

    await navigator.locks
        .request('bugman-graphs-standalone-${graph.id}',
            ((web.Lock lock) => transfer(lock).toJS).toJS)
        .toDart;
    if (failure != null) throw failure!;
  };
}

Future<String> _digest(String value) async {
  final buffer = await web.window.crypto.subtle
      .digest('SHA-256'.toJS, utf8.encode(value).toJS)
      .toDart as JSArrayBuffer;
  return buffer.toDart
      .asUint8List()
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}
