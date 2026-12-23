import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bugman_graphs/models/customer_file.dart';
import 'package:bugman_graphs/models/graph_document.dart';
import 'package:bugman_graphs/screens/home_screen.dart';
import 'package:bugman_graphs/services/bugman_portal_service.dart';
import 'package:bugman_graphs/services/bugman_portal_service_stub.dart';
import 'package:bugman_graphs/services/customer_files_service_stub.dart';
import 'package:bugman_graphs/services/graph_repository.dart';
import 'package:bugman_graphs/services/graph_repository_stub.dart';
import 'package:bugman_graphs/services/standalone_graph_transfer.dart';
import 'package:bugman_graphs/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _prefix = 'bill-tos/101 - A & B/202 - Main #1/';
const _folder = '${_prefix}bugman-graphs/';
const _copyKey = '${_folder}graph-copy.bgraph';
const _sourceKey = '${_folder}graph-original.bgraph';
const _location = {
  'billToNumber': '101',
  'locationNumber': '202',
  'prefix': _prefix,
};
const _match = CustomerSearchResult(
  billTo: CustomerBillTo(billToNumber: '101', billToName: 'A & B'),
  location: CustomerLocation(
    billToName: 'A & B',
    locationName: 'Main #1',
    billToNumber: '101',
    locationNumber: '202',
    customerLocationId: 'loc-2',
    billToId: 'account-1',
  ),
);

class _Customers extends UnavailableCustomerFilesService {
  List<CustomerSearchResult> matches = [_match];

  @override
  Future<List<CustomerSearchResult>> searchCustomers(String query) async {
    expect(query, '202');
    return matches;
  }
}

class _RawDevice extends MemoryGraphRepository {
  _RawDevice(this.raw);
  final Map<String, Object?> raw;

  @override
  Future<GraphDocument?> loadGraph(String id) async =>
      GraphDocument.fromJson(raw);
}

class _Portal extends UnavailableBugManPortalService {
  Map<String, String> location = _location;
  int? checkFailure;
  bool loseResponse = false;
  bool failBeforeSave = false;
  int saves = 0;
  String? storedKey;
  late GraphDocument stored;
  late Map<String, Uint8List> bytes;

  Future<http.Response> get(http.Request request) async {
    expect(request.method, 'GET');
    expect(request.url.origin, 'https://ops.holloman-ext.com');
    if (request.url.path == '/api/location') {
      expect(request.url.queryParameters, {'billTo': '101', 'location': '202'});
      return http.Response(jsonEncode({'location': location}), 200);
    }
    expect(request.url.path, '/api/bugman-graphs/load');
    expect(request.url.queryParameters['check'], '1');
    if (checkFailure != null) {
      return http.Response('{"error":"Not found."}', checkFailure!);
    }
    return request.url.queryParameters['key'] == storedKey
        ? http.Response('{"ok":true}', 200)
        : http.Response('{"error":"Uploaded graph not found."}', 404);
  }

  @override
  Future<PortalUploadResult> saveGraph(
      GraphDocument document, Map<String, Uint8List> blobs,
      {String? existingKey}) async {
    expect(existingKey, isNull);
    expect(storedKey, isNull, reason: 'Never post over an existing graph');
    saves++;
    if (failBeforeSave) throw http.ClientException('Offline');
    storedKey = _copyKey;
    stored = GraphDocument.fromJson(document.toJson());
    bytes = {...blobs};
    if (loseResponse) throw http.ClientException('Response lost');
    return const PortalUploadResult(key: _copyKey, message: 'Saved');
  }

  @override
  Future<PortalGraphPackage> loadGraph(String key) async {
    expect(key, storedKey);
    return PortalGraphPackage.fromResponse({
      'graph': {
        'type': 'bugman-graph',
        'version': 1,
        'document': stored.toJson(),
        'blobs': bytes.map((key, value) => MapEntry(key, base64Encode(value))),
      },
    });
  }
}

void main() {
  late MemoryGraphRepository repository;
  late _Portal portal;
  late _Customers customers;
  late GraphDocument source;
  late Map<String, Uint8List> photos;
  late Map<String, Object?> before;

  Future<Uri> prepare() => StandaloneGraphTransfer(
        repository: repository,
        portal: portal,
        customers: customers,
        client: MockClient(portal.get),
        digest: (value) async => const {
          'device': 'device-hash',
          '$_folder\ndevice': 'original',
          '$_folder\nstandalone-device-hash': 'copy',
        }[value]!,
      ).prepare(summaryForDocument(source));

  setUp(() async {
    repository = MemoryGraphRepository();
    portal = _Portal();
    customers = _Customers();
    source = GraphDocument.fromJson({
      'id': 'device',
      'createdAt': '2024-04-03T10:00:00.000Z',
      'updatedAt': '2025-02-03T10:00:00.000Z',
      'customer': {
        'name': 'Older label',
        'serviceAddress': 'Original address',
        'pestPacBillToNumber': '101',
        'pestPacLocationNumber': '202',
        'intakeDetails': {
          'customerLocationId': 'loc-2',
          'billToId': 'account-1'
        },
      },
      'wallSegments': [
        {
          'start': {'x': 7, 'y': 10},
          'end': {'x': 247, 'y': 10}
        }
      ],
      'annotations': [
        {
          'id': 'marker',
          'kind': 'marker',
          'markerType': 'moisture',
          'note': 'Check joist'
        },
        {
          'id': 'camera',
          'kind': 'photo',
          'attachmentIds': ['photo']
        },
      ],
      'attachments': [
        {
          'id': 'photo',
          'annotationId': 'camera',
          'byteSize': 3,
          'thumbnailKey': 'thumb'
        }
      ],
      'metadata': {'portalKey': 'company/wrong.bgraph', 'nextPhotoNumber': 2},
      'futureField': {'preserve': true},
    });
    photos = {
      'photo': Uint8List.fromList([23, 24, 25]),
      'thumb': Uint8List.fromList([78, 79]),
    };
    before = source.toJson();
    await repository.saveGraph(source, blobs: photos);
  });

  test('only the legacy production mount offers the transfer', () {
    expect(
        isLegacyGraphsPage(
            Uri.parse('https://ops.holloman-ext.com/bugman-graphs/?from=home')),
        isTrue);
    for (final page in [
      'https://graphs.holloman-ext.com/',
      'https://graphs.holloman-ext.com/bugman-graphs/',
      'https://ops.holloman-ext.com/',
      'https://preview.example.test/bugman-graphs/',
      'http://ops.holloman-ext.com/bugman-graphs/',
    ]) {
      expect(isLegacyGraphsPage(Uri.parse(page)), isFalse);
    }
  });

  test(
      'editable copy keeps geometry, metadata, photo and thumbnail and reuses the confirmed key',
      () async {
    final link = await prepare();
    expect(link.origin, 'https://graphs.holloman-ext.com');
    expect(link.path, '/');
    expect(link.queryParameters, {'graph': _copyKey});
    expect(portal.stored.toJson(), {...before, 'id': 'standalone-device-hash'});
    expect(portal.bytes, photos);
    expect(await prepare(), link);
    expect(portal.saves, 1);
    expect((await repository.listGraphs()).single.id, source.id);
    expect((await repository.loadGraph(source.id))!.toJson(), before);
    expect(await repository.loadBlob('photo'), photos['photo']);
    expect(await repository.loadBlob('thumb'), photos['thumb']);
  });

  test(
      'missing, malformed, ambiguous or inconsistent identity stops before a save',
      () async {
    for (final change in [
      {'pestPacLocationNumber': ''},
      {'pestPacBillToNumber': '10/1'},
      {
        'intakeDetails': {'customerLocationId': 'different'}
      },
      {
        'intakeDetails': {'billToId': 'different'}
      },
    ]) {
      final customer = source.customer;
      source.updateCustomer(
          GraphCustomerInfo.fromJson({...customer.toJson(), ...change}));
      await repository.saveGraph(source);
      await expectLater(prepare(), throwsA(StandaloneGraphIssue.destination));
      source.updateCustomer(customer);
    }
    await repository.saveGraph(source);
    customers.matches = [];
    await expectLater(prepare(), throwsA(StandaloneGraphIssue.destination));
    customers.matches = [_match, _match];
    await expectLater(prepare(), throwsA(StandaloneGraphIssue.destination));
    customers.matches = [_match];
    for (final change in [
      {'locationNumber': '203'},
      {'prefix': 'bill-tos/101 - A/999 - Wrong/'},
      {'prefix': ''},
    ]) {
      portal.location = {..._location, ...change};
      await expectLater(prepare(), throwsA(StandaloneGraphIssue.destination));
    }
    expect(portal.saves, 0);
  });

  for (final key in ['photo', 'thumb']) {
    test('missing $key prevents a partial save', () async {
      await repository.saveGraph(source, deletedBlobKeys: {key});
      await expectLater(prepare(), throwsA(StandaloneGraphIssue.photo));
      expect(portal.saves, 0);
      expect((await repository.loadGraph(source.id))!.toJson(), before);
    });
  }

  test('unknown 404, denied access and failed checks never authorize a write',
      () async {
    for (final code in [404, 403, 503, 401]) {
      portal.checkFailure = code;
      await expectLater(
          prepare(),
          throwsA(code == 401
              ? isA<PortalAuthenticationException>()
              : StandaloneGraphIssue.unconfirmed));
    }
    expect(portal.saves, 0);
  });

  for (final lost in [false, true]) {
    test(
        'retry after ${lost ? "lost response" : "failed save"} does not duplicate or modify the device drawing',
        () async {
      portal.failBeforeSave = !lost;
      portal.loseResponse = lost;
      await expectLater(prepare(), throwsA(isA<http.ClientException>()));
      expect((await repository.loadGraph(source.id))!.toJson(), before);
      expect(await repository.loadBlob('photo'), photos['photo']);
      portal.failBeforeSave = portal.loseResponse = false;
      expect((await prepare()).queryParameters['graph'], _copyKey);
      expect(portal.saves, lost ? 1 : 2);
    });
  }

  test('an existing shared original opens only when every byte matches',
      () async {
    portal.storedKey = _sourceKey;
    portal.stored = source;
    portal.bytes = {...photos};
    expect((await prepare()).queryParameters['graph'], _sourceKey);
    portal.bytes['photo'] = Uint8List.fromList([0, 1, 2]);
    await expectLater(prepare(), throwsA(StandaloneGraphIssue.conflict));
    expect(portal.saves, 0);
  });

  test(
      'retrying an older drawing with an ID-less note preserves real IDs and edits',
      () async {
    final raw = source.serializationState;
    final note = {'kind': 'text', 'note': 'Old note', 'futureField': 'keep'};
    (raw['annotations'] as List).insert(1, note);
    final original = jsonEncode(raw);
    repository = _RawDevice(raw);
    await repository.saveGraph(source, blobs: photos);
    portal.loseResponse = true;
    await expectLater(prepare(), throwsA(isA<http.ClientException>()));
    expect((await prepare()).queryParameters['graph'], _copyKey);
    expect(portal.stored.annotations.first.id, 'marker');
    expect(portal.stored.annotations.last.id, 'camera');
    expect(portal.stored.annotations[1].extraProperties['futureField'], 'keep');
    expect(jsonEncode(raw), original);
    note['note'] = 'Different note';
    await expectLater(prepare(), throwsA(StandaloneGraphIssue.conflict));
    expect(portal.saves, 1);
  });

  test('newer work in the shared copy is never replaced', () async {
    await prepare();
    portal.stored.replaceMetadata({'note': 'New work'});
    await expectLater(prepare(), throwsA(StandaloneGraphIssue.conflict));
    expect(portal.saves, 1);
    expect(portal.stored.metadata['note'], 'New work');
    expect((await repository.loadGraph(source.id))!.toJson(), before);
  });

  testWidgets(
      'gallery action blocks repeated taps and allows retry after failure',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.reset);
    final pending = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
        theme: buildBugManTheme().copyWith(
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        home: HomeScreen(
            repository: repository,
            openStandaloneGraph: (graph) async {
              expect(graph.id, source.id);
              if (++calls == 1) await pending.future;
            })));
    await tester.pumpAndSettle();
    final action = find.text('Open in standalone Graphs');
    final button =
        find.ancestor(of: action, matching: find.bySubtype<OutlinedButton>());
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    await tester.tap(action);
    await tester.tap(action, warnIfMissed: false);
    await tester.pump();
    expect(calls, 1);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    pending.completeError(http.ClientException('Offline'));
    await tester.pumpAndSettle();
    expect(find.textContaining('still on this device'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.byType(AlertDialog), findsNothing);
    expect(action, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
