import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../l10n/app_strings.dart';

class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  bool _handled = false;
  bool _decoding = false;

  bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    if (_isDesktop) {
      return Scaffold(
        appBar: AppBar(title: Text(strings.scanQr)),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const Icon(Icons.qr_code_2, size: 64),
              const SizedBox(height: 16),
              Text(strings.qrDesktopPlaceholder, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _decoding ? null : _pickQrImage,
                icon: _decoding
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.image_outlined),
                label: Text(
                  _decoding ? strings.loading : strings.decodeQrImage,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(strings.scanQr)),
      body: Stack(
        children: <Widget>[
          MobileScanner(
            onDetect: (capture) {
              if (_handled) return;
              for (final barcode in capture.barcodes) {
                final value = barcode.rawValue;
                if (value != null && value.isNotEmpty) {
                  _handled = true;
                  Navigator.of(context).pop(value);
                  return;
                }
              }
            },
          ),
          PositionedDirectional(
            start: 0,
            end: 0,
            bottom: 32,
            child: Center(
              child: Chip(
                avatar: const Icon(Icons.qr_code_scanner, size: 18),
                label: Text(strings.qrCameraHint),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickQrImage() async {
    final strings = AppStrings.of(context);
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: false,
    );
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final path = picked.files.single.path;
    if (path == null) {
      _showMessage(strings.fileReadFailed);
      return;
    }
    setState(() => _decoding = true);
    try {
      final capture = await MobileScannerController().analyzeImage(path);
      if (!mounted) return;
      String? value;
      for (final barcode in capture?.barcodes ?? const <Barcode>[]) {
        if (barcode.rawValue != null && barcode.rawValue!.isNotEmpty) {
          value = barcode.rawValue;
          break;
        }
      }
      if (value != null && value.isNotEmpty) {
        Navigator.of(context).pop(value);
      } else {
        // Was silent: user picked an image and nothing happened.
        _showMessage(strings.qrNotFound);
      }
    } on Object catch (e) {
      if (mounted) _showMessage('${strings.qrNotFound}: $e');
    } finally {
      if (mounted) setState(() => _decoding = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}
