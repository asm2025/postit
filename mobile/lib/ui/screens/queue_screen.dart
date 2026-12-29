import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/ui/screens/job_list_screen.dart';

/// What is waiting to go out or going out now, soonest first.
class QueueScreen extends StatelessWidget {
  const QueueScreen({super.key});

  @override
  Widget build(BuildContext context) => const JobListScreen(phase: JobPhaseDto.open);
}
