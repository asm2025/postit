import 'package:material_ui/material_ui.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

/// A view that arrives in a later D6 slice.
class PlaceholderScreen extends StatelessWidget {
  const PlaceholderScreen({super.key, required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: Theme.of(context).textTheme.headlineMedium, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(body, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    ),
  );
}

class CalendarPlaceholderScreen extends StatelessWidget {
  const CalendarPlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PlaceholderScreen(title: l.nav_calendar, body: l.placeholder_calendar_body);
  }
}

class ComposePlaceholderScreen extends StatelessWidget {
  const ComposePlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PlaceholderScreen(title: l.placeholder_compose_title, body: l.placeholder_compose_body);
  }
}

class PublishJobPlaceholderScreen extends StatelessWidget {
  const PublishJobPlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PlaceholderScreen(title: l.placeholder_publish_job_title, body: l.placeholder_publish_job_body);
  }
}

class DelegationsPlaceholderScreen extends StatelessWidget {
  const DelegationsPlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PlaceholderScreen(title: l.placeholder_delegations_title, body: l.placeholder_delegations_body);
  }
}

class AccountDetailPlaceholderScreen extends StatelessWidget {
  const AccountDetailPlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PlaceholderScreen(title: l.placeholder_account_title, body: l.placeholder_account_body);
  }
}
