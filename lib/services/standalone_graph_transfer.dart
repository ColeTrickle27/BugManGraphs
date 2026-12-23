import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/graph_document.dart';
import 'bugman_portal_service.dart';
import 'customer_files_service.dart';
import 'graph_repository.dart';

export 'standalone_graph_transfer_stub.dart'
    if (dart.library.html) 'standalone_graph_transfer_web.dart';

typedef OpenStandaloneGraph = Future<void> Function(SavedGraphSummary graph);

const _opsHost = 'ops.holloman-ext.com';

bool isLegacyGraphsPage(Uri page) =>
    page.isScheme('https') &&
    page.host == _opsHost &&
    page.port == 443 &&
    page.path.startsWith('/bugman-graphs/');

enum StandaloneGraphIssue implements Exception {
  destination('Couldn’t verify the customer and location. Use Job actions → '
      'Edit job information to select an existing customer and location.'),
  photo('A saved photo or thumbnail is missing. Recover it on this device '
      'before opening the graph in standalone Graphs.'),
  conflict('A shared graph already exists with different changes. '
      'Review it in Customer Files. Neither version was overwritten.'),
  unsupported('This drawing can’t be transferred as an editable copy. '
      'Open the original here to review it.'),
  browser(
      'Use an updated browser on this device to transfer the graph safely.'),
  unconfirmed('Couldn’t verify the copy in Customer Files. '
      'Check your connection and try again.');

  const StandaloneGraphIssue(this.message);
  final String message;
}

/// Reads the legacy gallery only. No draft metadata or transfer receipt is
/// written locally, even if the server saves the copy but the response is lost.
class StandaloneGraphTransfer {
  const StandaloneGraphTransfer({
    required this.repository,
    required this.customers,
    required this.portal,
    required this.client,
    required this.digest,
  });

  final GraphRepository repository;
  final CustomerFilesService customers;
  final BugManPortalService portal;
  final http.Client client;
  final Future<String> Function(String) digest;
  static const _timeout = Duration(seconds: 60);

  Future<Uri> prepare(SavedGraphSummary graph) async {
    final source = await repository.loadGraph(graph.id);
    if (source == null) throw StandaloneGraphIssue.unsupported;
    try {
      if (!graph.isPersisted ||
          source.id != graph.id ||
          source.id.trim().isEmpty ||
          source.requiresStationWorkspace ||
          source.extraProperties['_opsFinalization'] != null ||
          source.metadata['_opsFinalization'] != null) {
        throw StandaloneGraphIssue.unsupported;
      }
      final customer = source.customer;
      if (customer.pestPacBillToNumber != graph.job.pestPacBillToNumber ||
          customer.pestPacLocationNumber != graph.job.pestPacLocationNumber) {
        throw StandaloneGraphIssue.destination;
      }
      final prefix = await _verifiedPrefix(customer);
      final blobs = await _photos(source);
      // A separate, repeatable ID keeps later Saves on the old device draft
      // independent of the editable copy. A normal Save upserts by ID.
      final copyId = 'standalone-${await digest(source.id)}';
      final copy = _transferCopy(source, copyId);
      try {
        final copyKey = await _lookupKey(prefix, copy.id);
        if (!await _exists(copyKey)) {
          // The device gallery also caches files previously opened online.
          final originalKey = await _lookupKey(prefix, source.id);
          if (await _exists(originalKey)) {
            return await _verifiedLink(originalKey, source, blobs);
          }
          final result = await portal.saveGraph(copy, blobs).timeout(_timeout);
          if (result.key != copyKey) throw StandaloneGraphIssue.unconfirmed;
        }
        return await _verifiedLink(copyKey, copy, blobs);
      } finally {
        copy.dispose();
      }
    } finally {
      source.dispose();
    }
  }

  GraphDocument _transferCopy(GraphDocument source, String copyId) {
    // The normal reader generates a fresh random ID each time an older note
    // lacks one. Assign only those missing IDs on a detached snapshot so a
    // retry can compare the full saved drawing, including all existing IDs.
    final raw = source.serializationState;
    final snapshot = raw.isEmpty ? source.toJson() : raw;
    final objects = snapshot['graphObjects'];
    final rows = (objects is Map && objects.isNotEmpty
        ? objects
        : snapshot)['annotations'];
    if (rows is List) {
      final ids = source.annotations.map((item) => item.id).toSet();
      for (final (index, row) in rows.indexed) {
        if (row is Map && (row['id'] == null || row['id'] == '')) {
          final id = '$copyId-annotation-$index';
          if (!ids.add(id)) throw StandaloneGraphIssue.unsupported;
          row['id'] = id;
        }
      }
    }
    return GraphDocument.fromJson(snapshot..['id'] = copyId);
  }

  Future<String> _verifiedPrefix(GraphCustomerInfo customer) async {
    final billTo = customer.pestPacBillToNumber.trim();
    final location = customer.pestPacLocationNumber.trim();
    final validNumber = RegExp(r'^[A-Za-z0-9-]{1,40}$');
    if (!validNumber.hasMatch(billTo) || !validNumber.hasMatch(location)) {
      throw StandaloneGraphIssue.destination;
    }
    final matches =
        (await customers.searchCustomers(location).timeout(_timeout)).where(
            (row) =>
                row.billTo.billToNumber == billTo &&
                row.location.billToNumber == billTo &&
                row.location.locationNumber == location);
    final identity = matches.singleOrNull?.location;
    bool agrees(String field, String current) {
      final saved = customer.intakeDetails[field]?.trim() ?? '';
      return saved.isEmpty || saved == current;
    }

    if (identity == null ||
        identity.customerLocationId.isEmpty ||
        !agrees('customerLocationId', identity.customerLocationId) ||
        !agrees('billToId', identity.billToId)) {
      throw StandaloneGraphIssue.destination;
    }
    // Use the same exact Customer Files resolver as /save. Never reconstruct
    // the location prefix from names, addresses or graph metadata.
    final response = await _get('/api/location', {
      'billTo': billTo,
      'location': location,
    });
    if (response.statusCode == 404) throw StandaloneGraphIssue.destination;
    final row = _payload(response)['location'];
    if (row is! Map ||
        row['billToNumber'] != billTo ||
        row['locationNumber'] != location ||
        row['prefix'] is! String) {
      throw StandaloneGraphIssue.destination;
    }
    final prefix = row['prefix'] as String;
    final parts = prefix.split('/');
    if (parts.length != 4 ||
        parts.first != 'bill-tos' ||
        parts.last.isNotEmpty ||
        parts[1].split(' - ').first != billTo ||
        parts[2].split(' - ').first != location ||
        prefix.contains('\\') ||
        prefix.contains('../')) {
      throw StandaloneGraphIssue.destination;
    }
    return '${prefix}bugman-graphs/';
  }

  Future<Map<String, Uint8List>> _photos(GraphDocument document) async {
    final attachments = document.attachments;
    final ids = attachments.map((item) => item.id).toSet();
    if (ids.contains('') ||
        ids.length != attachments.length ||
        document.photos.any((photo) => photo.attachmentIds.isEmpty) ||
        document.annotations
            .expand((item) => item.attachmentIds)
            .any((id) => !ids.contains(id))) {
      throw StandaloneGraphIssue.photo;
    }
    final blobs = <String, Uint8List>{};
    for (final attachment in attachments) {
      for (final key in [
        attachment.blobKey,
        if (attachment.thumbnailKey.isNotEmpty) attachment.thumbnailKey,
      ]) {
        final bytes = await repository.loadBlob(key);
        if (key.isEmpty ||
            bytes == null ||
            bytes.isEmpty ||
            (key == attachment.blobKey &&
                attachment.byteSize > 0 &&
                bytes.length != attachment.byteSize)) {
          throw StandaloneGraphIssue.photo;
        }
        blobs[key] = bytes;
      }
    }
    return blobs;
  }

  // Read-only preflight mirrors Ops' newCanonicalGraphKey. /save always
  // resolves its own destination and is never passed an overwrite key.
  Future<String> _lookupKey(String prefix, String id) async =>
      '${prefix}graph-${await digest('$prefix\n$id')}.bgraph';

  Future<bool> _exists(String key) async {
    final response = await _get('/api/bugman-graphs/load', {
      'key': key,
      'check': '1',
    });
    if (response.statusCode == 404 &&
        jsonDecode(response.body)['error'] == 'Uploaded graph not found.') {
      return false;
    }
    if (_payload(response)['ok'] != true) {
      throw StandaloneGraphIssue.unconfirmed;
    }
    return true;
  }

  Future<http.Response> _get(String path, Map<String, String> params) async {
    final response =
        await client.get(Uri.https(_opsHost, path, params)).timeout(_timeout);
    if (response.statusCode == 401) {
      throw const PortalAuthenticationException('https://$_opsHost/');
    }
    return response;
  }

  Map<String, dynamic> _payload(http.Response response) {
    if (response.statusCode != 200) throw StandaloneGraphIssue.unconfirmed;
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  Future<Uri> _verifiedLink(
      String key, GraphDocument expected, Map<String, Uint8List> blobs) async {
    final saved = await portal.loadGraph(key).timeout(_timeout);
    try {
      if (saved.isFinalized ||
          saved.document.requiresStationWorkspace ||
          jsonEncode(saved.document.toJson()) !=
              jsonEncode(expected.toJson()) ||
          saved.blobs.length != blobs.length ||
          blobs.entries
              .any((item) => !listEquals(saved.blobs[item.key], item.value))) {
        throw StandaloneGraphIssue.conflict;
      }
      return Uri.https('graphs.holloman-ext.com', '/', {'graph': key});
    } finally {
      saved.document.dispose();
    }
  }
}
