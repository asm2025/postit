import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/push/workmanager_scheduler.dart';

/// Schedules the background unread poll.
abstract interface class PollingSchedulerGateway {
  Future<void> initialize();
  Future<void> enable();
  Future<void> disable();
}

class NoopPollingScheduler implements PollingSchedulerGateway {
  const NoopPollingScheduler();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> enable() async {}

  @override
  Future<void> disable() async {}
}

/// The polling scheduler gateway; overridden in tests with an inert fake.
final pollingSchedulerProvider = Provider<PollingSchedulerGateway>((ref) => WorkmanagerPollingScheduler());
