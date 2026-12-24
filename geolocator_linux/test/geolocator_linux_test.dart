// package:dbus cannot authenticate on macOS.
@TestOn('linux')
library;

import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_linux/geolocator_linux.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

const _root = '/org/freedesktop/portal/desktop';
const _portal = 'org.freedesktop.portal';

/// Records `Close` calls on a request or session.
class _Handle extends DBusObject {
  _Handle(super.path, this.onClose);

  final void Function() onClose;

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.name != 'Close') return DBusMethodErrorResponse.unknownMethod();
    onClose();
    return DBusMethodSuccessResponse();
  }
}

class _FakePortal extends DBusObject {
  _FakePortal() : super(DBusObjectPath(_root));

  bool disabled = false;

  /// The response to Start, or null to leave the prompt open.
  int? response = 0;
  bool updateBeforeResponse = false;
  Map<String, DBusValue> options = {};
  late DBusObjectPath session;
  int sessionsClosed = 0;
  int requestsClosed = 0;
  final started = Completer<void>();

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != '$_portal.Location') {
      return DBusMethodErrorResponse.unknownInterface();
    }
    final sender = call.sender!.substring(1).replaceAll('.', '_');
    if (call.name == 'CreateSession') {
      if (disabled) {
        return DBusMethodErrorResponse('$_portal.Error.NotAllowed', [
          const DBusString('Location services disabled'),
        ]);
      }
      options = call.values.first.asStringVariantDict();
      final token = options['session_handle_token']!.asString();
      session = DBusObjectPath('$_root/session/$sender/$token');
      await client!.registerObject(_Handle(session, () => sessionsClosed++));
      return DBusMethodSuccessResponse([session]);
    }
    final token = call.values[2]
        .asStringVariantDict()['handle_token']!
        .asString();
    final request = _Handle(
      DBusObjectPath('$_root/request/$sender/$token'),
      () => requestsClosed++,
    );
    await client!.registerObject(request);
    if (updateBeforeResponse) await update();
    // As the real portal can, respond before the method returns.
    if (response case final code?) {
      await request.emitSignal('$_portal.Request', 'Response', [
        DBusUint32(code),
        DBusDict.stringVariant({}),
      ]);
    }
    if (!started.isCompleted) started.complete();
    return DBusMethodSuccessResponse([request.path]);
  }

  Future<void> update({double accuracy = 25, DBusObjectPath? to}) =>
      emitSignal('$_portal.Location', 'LocationUpdated', [
        to ?? session,
        DBusDict.stringVariant({
          'Latitude': const DBusDouble(37.5),
          'Longitude': const DBusDouble(-122.25),
          'Accuracy': DBusDouble(accuracy),
          'Altitude': const DBusDouble(-double.maxFinite),
          'Speed': const DBusDouble(-1),
          'Heading': const DBusDouble(-1),
          'Timestamp': DBusStruct([
            const DBusUint64(1798132481),
            const DBusUint64(500000),
          ]),
        }),
      ]);

  Future<void> endSession() => client!.emitSignal(
    path: session,
    interface: '$_portal.Session',
    name: 'Closed',
    values: [DBusDict.stringVariant({})],
  );
}

void main() {
  late DBusServer server;
  late DBusAddress address;
  late DBusClient portalClient;
  late _FakePortal portal;
  late GeolocatorLinux geolocator;

  setUp(() async {
    server = DBusServer();
    address = await server.listenAddress(DBusAddress('unix:dir=/tmp'));
    portalClient = DBusClient(address);
    portal = _FakePortal();
    await portalClient.registerObject(portal);
    await portalClient.requestName('$_portal.Desktop');
    geolocator = GeolocatorLinux(createClient: () => DBusClient(address));
  });

  tearDown(() async {
    await portalClient.close();
    await server.close();
  });

  test('checkPermission does not contact the portal', () async {
    expect(
      await geolocator.checkPermission(),
      LocationPermission.unableToDetermine,
    );
    expect(portal.options, isEmpty);
  });

  test('requestPermission maps the answer and closes the session', () async {
    expect(await geolocator.requestPermission(), LocationPermission.whileInUse);
    expect(portal.sessionsClosed, 1);
    portal.response = 1;
    expect(
      await geolocator.requestPermission(),
      LocationPermission.deniedForever,
    );
  });

  test('isLocationServiceEnabled does not start a request', () async {
    expect(await geolocator.isLocationServiceEnabled(), isTrue);
    expect(portal.started.isCompleted, isFalse);
    portal.disabled = true;
    expect(await geolocator.isLocationServiceEnabled(), isFalse);
  });

  test('location off is a clear error', () async {
    portal.disabled = true;
    await expectLater(
      geolocator.getCurrentPosition(),
      throwsA(isA<LocationServiceDisabledException>()),
    );
    await expectLater(
      geolocator.requestPermission(),
      throwsA(isA<LocationServiceDisabledException>()),
    );
  });

  test('no portal is a clear error', () async {
    await portalClient.releaseName('$_portal.Desktop');
    expect(await geolocator.isLocationServiceEnabled(), isFalse);
    await expectLater(
      geolocator.getCurrentPosition(),
      throwsA(isA<PositionUpdateException>()),
    );
  });

  test('no session bus is a clear error', () async {
    geolocator = GeolocatorLinux(
      createClient: () => DBusClient(DBusAddress('unix:path=/tmp/no-such-bus')),
    );
    await expectLater(
      geolocator.getCurrentPosition(),
      throwsA(isA<PositionUpdateException>()),
    );
  });

  test('a refusal and a failed start are different errors', () async {
    portal.response = 1;
    await expectLater(
      geolocator.getCurrentPosition(),
      throwsA(isA<PermissionDeniedException>()),
    );
    portal.response = 2;
    await expectLater(
      geolocator.getCurrentPosition(),
      throwsA(isA<PositionUpdateException>()),
    );
  });

  test(
    'getCurrentPosition keeps a position sent before the response',
    () async {
      portal.updateBeforeResponse = true;
      final position = await geolocator.getCurrentPosition();
      expect(position.latitude, 37.5);
      expect(position.longitude, -122.25);
      expect(position.accuracy, 25);
      expect(position.hasAccuracy, isTrue);
      expect(position.hasAltitude, isFalse);
      expect(position.hasSpeed, isFalse);
      expect(position.hasHeading, isFalse);
      expect(
        position.timestamp,
        DateTime.fromMillisecondsSinceEpoch(1798132481500, isUtc: true),
      );
      expect(portal.sessionsClosed, 1);
    },
  );

  test('the stream sends its own updates until it is canceled', () async {
    final accuracies = <double>[];
    final second = Completer<void>();
    final subscription = geolocator
        .getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 7,
          ),
        )
        .listen((position) {
          accuracies.add(position.accuracy);
          if (accuracies.length == 2) second.complete();
        });
    await portal.started.future;
    await portal.update(accuracy: 1, to: DBusObjectPath('$_root/session/x/y'));
    await portal.update(accuracy: 900);
    await portal.update(accuracy: 30);
    await second.future;
    await subscription.cancel();
    expect(accuracies, [900, 30]);
    expect(portal.options['accuracy']!.asUint32(), 4);
    expect(portal.options['distance-threshold']!.asUint32(), 7);
    expect(portal.sessionsClosed, 1);
  });

  test('timeLimit does not include the prompt', () async {
    portal.response = null;
    var ended = false;
    final subscription = geolocator
        .getPositionStream(
          locationSettings: const LocationSettings(
            timeLimit: Duration(milliseconds: 50),
          ),
        )
        .listen(null, onError: (_) => ended = true);
    await portal.started.future;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(ended, isFalse);
    await subscription.cancel();
    expect(portal.requestsClosed, 1, reason: 'cancel dismisses the prompt');
  });

  test('timeLimit ends a request without a position', () async {
    await expectLater(
      geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          timeLimit: Duration(milliseconds: 50),
        ),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  Future<void> expectStreamReports(Future<void> Function() end) async {
    final first = Completer<void>();
    final done = Completer<void>();
    final errors = <Object>[];
    geolocator.getPositionStream().listen(
      (_) => first.complete(),
      onError: errors.add,
      onDone: done.complete,
    );
    await portal.started.future;
    await portal.update();
    await first.future;
    await end();
    await done.future;
    expect(errors, [isA<PositionUpdateException>()]);
  }

  test('the stream reports that the portal ends the session', () async {
    await expectStreamReports(() => portal.endSession());
  });

  test('the stream reports that the portal stops', () async {
    await expectStreamReports(
      () => portalClient.releaseName('$_portal.Desktop'),
    );
  });

  test('cancel right after listen does not start a request', () async {
    final subscription = geolocator.getPositionStream().listen(null);
    await subscription.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(portal.started.isCompleted, isFalse);
  });
}
