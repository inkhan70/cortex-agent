/// Static product metadata surfaced by the About surfaces.
///
/// Kept in one place so the Settings card and the dedicated About screen can
/// never drift apart.
library;

const String kAppName = 'Cortex AI Agent';

/// Keep in sync with the `version:` field in pubspec.yaml.
const String kAppVersion = '1.4.0';
const String kAppBuild = '5';

/// Core capabilities, listed on the About screen.
const List<String> kAppHighlights = <String>[
  'Autonomous Cortex Loop: Init → Generate → Resolve → Lint → Test → Build → Evaluate → Review & Deploy',
  'Self-evaluation with a configurable 0–100 score threshold and automatic correction rounds',
  'Five cloud providers: Gemini, GPT (OpenAI), Claude (Anthropic), OpenRouter and DeepSeek',
  'Offline-first fallback so the agent keeps working without a network or API key',
  'Agent Actions: Photos, Camera, Avatar, Images, Music, Canvas, Deep research and Guided learning',
];

/// Exact attribution line required by the project owner.
const String kAboutCredit =
    'created by Cluster_Lab,with ,inayatkhan091@gmail.com';
