import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/ui/screens/job_list_screen.dart';

/// Posts that have gone out, or stopped, newest first.
class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context) => const JobListScreen(phase: JobPhaseDto.finished);
}
