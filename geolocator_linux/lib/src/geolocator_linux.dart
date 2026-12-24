import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

import 'location_portal.dart';

/// The Linux implementation of [GeolocatorPlatform], on the XDG Location
/// portal.
class GeolocatorLinux extends GeolocatorPlatform {
  /// Creates an instance. Each request uses its own [createClient] connection.
  GeolocatorLinux({this._createClient = DBusClient.session});

  final DBusClient Function() _createClient;

  /// Registers this class as the default [GeolocatorPlatform].
  static void registerWith() {
    GeolocatorPlatform.instance = GeolocatorLinux();
  }

  /// Always [LocationPermission.unableToDetermine]: the portal cannot report
  /// permission without a request that can prompt.
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.unableToDetermine;

  /// Starts and ends a location request, which prompts if the portal needs to.
  ///
  /// The portal lets unsandboxed apps through without a prompt. It saves a
  /// refusal and does not ask again, so a refusal is
  /// [LocationPermission.deniedForever].
  @override
  Future<LocationPermission> requestPermission() async {
    final session = LocationPortalSession(_createClient);
    try {
      await session.start();
      return LocationPermission.whileInUse;
    } on PermissionDeniedException {
      return LocationPermission.deniedForever;
    } finally {
      await session.close();
    }
  }

  /// Whether the portal accepts location requests. Never prompts.
  @override
  Future<bool> isLocationServiceEnabled() async {
    final session = LocationPortalSession(_createClient);
    try {
      await session.create();
      return true;
    } on LocationServiceDisabledException {
      return false;
    } on LocationPortalMissingException {
      return false;
    } finally {
      await session.close();
    }
  }

  /// Always null: the portal has no cached position.
  @override
  Future<Position?> getLastKnownPosition({
    bool forceLocationManager = false,
  }) async => null;

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) =>
      getPositionStream(locationSettings: locationSettings).first;

  /// Position updates, until the listener cancels. Supports one listener.
  ///
  /// [LocationSettings.timeLimit] starts after the user answers the prompt,
  /// and again after each position.
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    final settings = locationSettings ?? const LocationSettings();
    final session = LocationPortalSession(
      _createClient,
      accuracy: settings.accuracy,
      distanceFilter: settings.distanceFilter,
    );
    final timeLimit = settings.timeLimit;
    late final StreamController<Position> controller;
    Timer? timer;

    void fail(Object error, [StackTrace? stackTrace]) {
      if (controller.isClosed) return;
      timer?.cancel();
      controller.addError(error, stackTrace);
      unawaited(controller.close());
      unawaited(session.close());
    }

    void restartTimer() {
      timer?.cancel();
      if (timeLimit == null || controller.isClosed) return;
      timer = Timer(
        timeLimit,
        () => fail(
          TimeoutException('No location within the time limit.', timeLimit),
        ),
      );
    }

    controller = StreamController<Position>(
      onListen: () async {
        try {
          await session.start(
            onPosition: (position) {
              if (controller.isClosed || !controller.hasListener) return;
              restartTimer();
              controller.add(position);
            },
            onError: fail,
          );
          // A position can arrive before the portal reports the start.
          if (timer == null && controller.hasListener) restartTimer();
        } catch (error, stackTrace) {
          if (controller.hasListener) fail(error, stackTrace);
        }
      },
      onCancel: () async {
        timer?.cancel();
        await session.close();
      },
    );
    return controller.stream;
  }

  /// Always [LocationAccuracyStatus.unknown]. Use [Position.accuracy].
  @override
  Future<LocationAccuracyStatus> getLocationAccuracy() async =>
      LocationAccuracyStatus.unknown;

  /// Always false: there is no portal for this.
  @override
  Future<bool> openAppSettings() async => false;

  /// Always false: there is no portal for this.
  @override
  Future<bool> openLocationSettings() async => false;
}
