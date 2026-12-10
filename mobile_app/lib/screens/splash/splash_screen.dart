import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import 'dart:async';
import '../../services/api_service.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _navigateToNext();
  }

  void _navigateToNext() async {
    // Wait for 3 seconds as requested
    await Future.delayed(const Duration(seconds: 3));
    
    if (mounted) {
      // Check auth status and navigate accordingly
      final nextRoute = ApiService.isLoggedIn ? '/home' : '/login';
      Navigator.pushReplacementNamed(context, nextRoute);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,   // LocusGround paints the page
      // No mark here.
      //
      // Android 12 and later show their own splash on launch, built from the
      // app icon -- which IS the LOCUS mark. Drawing it again on this screen
      // meant the logo animated in twice on every cold start: once from the
      // system, once from Flutter, a beat apart.
      //
      // What is left is the part only this screen can do: decide whether the
      // session is still good and route accordingly. The spinner says that is
      // happening; the system splash has already shown who we are.
      body: Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            // The token, not the hex it happened to equal. A literal here
            // is a colour no theme change can reach.
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
          ),
        ),
      ),
    );
  }
}
