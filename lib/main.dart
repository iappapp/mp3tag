import 'package:flutter/material.dart';

import 'app/ui/home_page.dart';

void main() {
  runApp(const Mp3TagApp());
}

class Mp3TagApp extends StatelessWidget {
  const Mp3TagApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'mp3tag',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0A64E8),
          brightness: Brightness.light,
          surface: Colors.white,
        ),
        scaffoldBackgroundColor: Colors.white,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
      ),
      home: const HomePage(),
    );
  }
}
