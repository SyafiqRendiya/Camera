import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'screens/pro_camera_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.black,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const FramedProApp());
}

class FramedProApp extends StatelessWidget {
  const FramedProApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Framed Pro',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFACC15),
          secondary: Color(0xFF22C55E),
          surface: Color(0xFF101014),
        ),
      ),
      home: const ProCameraScreen(),
    );
  }
}
