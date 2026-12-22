import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'screens/camera_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Lock portrait mode agar perhitungan koordinat ML Kit konsisten
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);

  // Immersive dark system bar
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0D0D0F),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  List<CameraDescription> cameras = [];
  try {
    cameras = await availableCameras();
  } on CameraException catch (e) {
    debugPrint('Gagal membaca kamera: ${e.code} - ${e.description}');
  }

  runApp(FramedMvpApp(cameras: cameras));
}

class FramedMvpApp extends StatelessWidget {
  final List<CameraDescription> cameras;

  const FramedMvpApp({super.key, required this.cameras});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Framed MVP',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0D0D0F),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFACC15), // Kuning framing lock
          secondary: Color(0xFF22C55E), // Hijau aligned lock
          surface: Color(0xFF16161A),
          onPrimary: Color(0xFF0D0D0F),
          onSurface: Colors.white,
        ),
        useMaterial3: true,
      ),
      home: CameraScreen(cameras: cameras),
    );
  }
}
