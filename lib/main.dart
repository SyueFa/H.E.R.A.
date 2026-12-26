import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'models/app_theme.dart';
import 'screens/root_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 拍攝、補光校正與遮罩座標都以直式畫面為準。
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const WoundApp());
}

class WoundApp extends StatelessWidget {
  const WoundApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '邊緣運算傷口辨識系統',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.theme(),
      home: const RootShell(),
    );
  }
}
