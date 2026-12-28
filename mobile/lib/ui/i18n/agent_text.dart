import 'package:postit/api/exports.dart';

/// The text of an agent-declared message. The app ships English only, so it reads the agent's
/// own English default directly; a future language catalog looks up `agents:<key>` first.
String agentText(Message message) => message.en;
