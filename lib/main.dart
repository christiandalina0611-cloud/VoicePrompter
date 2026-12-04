import 'package:material_ui/material_ui.dart';

import 'screens/script_library_screen.dart';
import 'services/storage_service.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final storageService = await StorageService.create();
  runApp(VoicePrompterApp(storageService: storageService));
}

class VoicePrompterApp extends StatelessWidget {
  final StorageService? storageService;

  const VoicePrompterApp({
    super.key,
    this.storageService,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VoicePrompter',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: AppTheme.darkTheme,
      home: ScriptLibraryScreen(storageService: storageService),
    );
  }
}
