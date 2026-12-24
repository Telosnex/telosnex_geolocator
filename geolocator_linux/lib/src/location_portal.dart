import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

const _portalName = 'org.freedesktop.portal.Desktop';
const _portalPath = '/org/freedesktop/portal/desktop';
const _locationInterface = 'org.freedesktop.portal.Location';
const _requestInterface = 'org.freedesktop.portal.Request';
const _sessionInterface = 'org.freedesktop.portal.Session';

/// The first call can start the portal, which can wait 25 s for a backend.
const _callTimeout = Duration(seconds: 40);

/// How long to wait for the portal to end a request or session.
const _closeTimeout = Duration(seconds: 2);

/// Thrown when the desktop has no Location portal.
class LocationPortalMissingException extends PositionUpdateException {
  /// Creates the exception.
  const LocationPortalMissingException()
    : super('This desktop has no Location portal.');
}

/// One Location portal session, on its own D-Bus connection.
class LocationPortalSession {
  /// Creates a session object. Nothing happens until [create] or [start].
  LocationPortalSession(
    this._createClient, {
    this.accuracy = LocationAccuracy.best,
    this.distanceFilter = 0,
  });

  final DBusClient Function() _createClient;

  /// The accuracy to request.
  final LocationAccuracy accuracy;

  /// The distance between updates, in meters.
  final int distanceFilter;

  static int _nextToken = 0;

  final List<StreamSubscription<Object?>> _subscriptions = [];
  final Completer<void> _closed = Completer<void>();
  DBusClient? _client;
  DBusObjectPath? _session;
  DBusObjectPath? _pendingRequest;
  Future<void>? _closing;

  /// Creates the portal session. Never prompts.
  Future<void> create() => _translateErrors(() async {
    final client = _client = _createClient();
    final reply = await _call(client, 'CreateSession', [
      DBusDict.stringVariant({
        'session_handle_token': DBusString(_token()),
        'distance-threshold': DBusUint32(distanceFilter),
        'accuracy': DBusUint32(_accuracyLevel(accuracy)),
      }),
    ]);
    // The portal sends type `s`, not `o`.
    _session = DBusObjectPath(reply.returnValues.first.asString());
  });

  /// Creates and starts the session. This can prompt, and then waits for the
  /// answer without a time limit.
  Future<void> start({
    void Function(Position position)? onPosition,
    void Function(Object error)? onError,
  }) async {
    await create();
    await _translateErrors(() async {
      if (_closing != null) return;
      final client = _client!;
      final session = _session!;
      final token = _token();
      final sender = client.uniqueName.substring(1).replaceAll('.', '_');
      final request = DBusObjectPath('$_portalPath/request/$sender/$token');
      final response = Completer<int>();
      // An error can arrive before the code below waits for the response.
      response.future.ignore();

      void lost(String message) {
        final error = PositionUpdateException(message);
        if (!response.isCompleted) {
          response.completeError(error);
        } else {
          onError?.call(error);
        }
      }

      void listen(
        String interface,
        String name,
        DBusObjectPath path,
        void Function(DBusSignal signal) onSignal,
      ) {
        _subscriptions.add(
          DBusSignalStream(
            client,
            sender: _portalName,
            interface: interface,
            name: name,
            path: path,
          ).listen(onSignal, onError: (Object error) => lost('$error')),
        );
      }

      listen(_requestInterface, 'Response', request, (signal) {
        if (!response.isCompleted) {
          response.complete(signal.values.first.asUint32());
        }
      });
      listen(
        _locationInterface,
        'LocationUpdated',
        DBusObjectPath(_portalPath),
        (signal) {
          if (onPosition == null ||
              signal.values.first.asString() != session.value) {
            return;
          }
          final Position position;
          try {
            position = positionFromPortal(
              signal.values[1].asStringVariantDict(),
            );
          } catch (error) {
            lost('$error');
            return;
          }
          onPosition(position);
        },
      );
      // The portal also closes the session after a refusal. It sends the
      // response, which has the reason, first.
      listen(_sessionInterface, 'Closed', session, (_) {
        _session = null;
        lost('The Location portal ended the session.');
      });
      _subscriptions.add(
        client.nameOwnerChanged.listen((event) {
          if (event.name != _portalName) return;
          _session = null;
          lost('The Location portal stopped.');
        }),
      );
      // The bus answers in order, so the subscriptions above are active after
      // this reply.
      await client.getNameOwner(_portalName).timeout(_callTimeout);
      if (_closing != null) return;

      _pendingRequest = request;
      await _call(client, 'Start', [
        session,
        const DBusString(''),
        DBusDict.stringVariant({'handle_token': DBusString(token)}),
      ]);
      final code = await Future.any([
        response.future,
        _closed.future.then((_) => 0),
      ]);
      _pendingRequest = null;
      switch (code) {
        case 0:
          return;
        case 1:
          throw const PermissionDeniedException(null);
        default:
          throw const PositionUpdateException(
            'The Location portal could not start.',
          );
      }
    });
  }

  /// Ends the session and asks the portal to close an open request.
  ///
  /// xdg-desktop-portal 1.21.1 with the KDE backend does not reply while its
  /// prompt is open, so this waits for [_closeTimeout] and the prompt stays.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed.complete();
    final client = _client;
    if (client == null) return;
    final request = _pendingRequest;
    final session = _session;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel().catchError((_) {}));
    }
    try {
      await Future.wait([
        if (request != null) _closeHandle(client, request, _requestInterface),
        if (session != null) _closeHandle(client, session, _sessionInterface),
      ]).timeout(_closeTimeout);
    } catch (_) {
      // The portal also ends the session when the connection closes.
    }
    try {
      await client.close();
    } catch (_) {
      // The connection failed earlier.
    }
  }

  static Future<void> _closeHandle(
    DBusClient client,
    DBusObjectPath path,
    String interface,
  ) => client.callMethod(
    destination: _portalName,
    path: path,
    interface: interface,
    name: 'Close',
  );

  static Future<DBusMethodSuccessResponse> _call(
    DBusClient client,
    String name,
    List<DBusValue> values,
  ) => client
      .callMethod(
        destination: _portalName,
        path: DBusObjectPath(_portalPath),
        interface: _locationInterface,
        name: name,
        values: values,
      )
      .timeout(_callTimeout);

  static String _token() => 'geolocator_${_nextToken++}';

  static Future<void> _translateErrors(Future<void> Function() body) async {
    try {
      await body();
    } on PermissionDeniedException {
      rethrow;
    } on PositionUpdateException {
      rethrow;
    } on DBusMethodResponseException catch (error) {
      if (error.errorName == 'org.freedesktop.portal.Error.NotAllowed') {
        throw const LocationServiceDisabledException();
      }
      if (error is DBusServiceUnknownException ||
          error is DBusUnknownObjectException ||
          error is DBusUnknownInterfaceException ||
          error is DBusUnknownMethodException) {
        throw const LocationPortalMissingException();
      }
      throw PositionUpdateException('$error');
    } on TimeoutException {
      throw const PositionUpdateException(
        'The Location portal did not respond.',
      );
    } catch (error) {
      throw PositionUpdateException('Cannot use the Location portal: $error');
    }
  }
}

int _accuracyLevel(LocationAccuracy accuracy) => switch (accuracy) {
  LocationAccuracy.lowest => 1, // Country
  LocationAccuracy.reduced || LocationAccuracy.low => 2, // City
  LocationAccuracy.medium => 3, // Neighborhood
  LocationAccuracy.high => 4, // Street
  LocationAccuracy.best || LocationAccuracy.bestForNavigation => 5, // Exact
};

/// Converts the portal's location. GeoClue sends -1 for an unknown speed or
/// heading, and the lowest double for an unknown altitude.
Position positionFromPortal(Map<String, DBusValue> location) {
  double? read(String key, double minimum) {
    final value = location[key]?.asDouble();
    return value == null || !value.isFinite || value < minimum ? null : value;
  }

  final latitude = read('Latitude', -90);
  final longitude = read('Longitude', -180);
  if (latitude == null || longitude == null) {
    throw const PositionUpdateException(
      'The Location portal sent a location without coordinates.',
    );
  }
  final accuracy = read('Accuracy', 0);
  final altitude = read('Altitude', -100000);
  final speed = read('Speed', 0);
  final heading = read('Heading', 0);
  final time = location['Timestamp']?.asStruct();
  return Position(
    latitude: latitude,
    longitude: longitude,
    timestamp: time == null
        ? DateTime.now().toUtc()
        : DateTime.fromMicrosecondsSinceEpoch(
            time[0].asUint64() * Duration.microsecondsPerSecond +
                time[1].asUint64(),
            isUtc: true,
          ),
    accuracy: accuracy ?? 0,
    hasAccuracy: accuracy != null,
    altitude: altitude ?? 0,
    hasAltitude: altitude != null,
    altitudeAccuracy: 0,
    heading: heading ?? 0,
    hasHeading: heading != null,
    headingAccuracy: 0,
    speed: speed ?? 0,
    hasSpeed: speed != null,
    speedAccuracy: 0,
  );
}
