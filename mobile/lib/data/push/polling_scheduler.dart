import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Schedules the background unread poll. Implemented by WorkManager on Android in Task 4's
/// scheduler; a no-op until then.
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

/// The polling scheduler gateway; overridden in tests and swapped for the WorkManager
/// implementation.
final pollingSchedulerProvider = Provider<PollingSchedulerGateway>((ref) => const NoopPollingScheduler());
