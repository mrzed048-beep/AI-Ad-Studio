import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

void main() => runApp(const AIAdStudioApp());

class AIAdStudioApp extends StatelessWidget {
  const AIAdStudioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AI Ad Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      home: const StudioHomePage(),
    );
  }
}

class StudioHomePage extends StatefulWidget {
  const StudioHomePage({super.key});

  @override
  State<StudioHomePage> createState() => _StudioHomePageState();
}

class _StudioHomePageState extends State<StudioHomePage> {
  final _promptController = TextEditingController();
  final _picker = ImagePicker();
  XFile? _productImage;
  String _language = 'فارسی';
  String _format = 'YouTube افقی (16:9)';
  bool _isPreparing = false;

  Future<void> _chooseImage() async {
    final image = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (image != null && mounted) {
      setState(() => _productImage = image);
    }
  }

  void _startAdCreation() {
    if (_promptController.text.trim().isEmpty && _productImage == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('متن تبلیغ را بنویسید یا عکس محصول را انتخاب کنید.')),
      );
      return;
    }
    setState(() => _isPreparing = true);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('نسخه آزمایشی'),
        content: const Text(
          'صفحه برنامه آماده است، اما موتور هوش مصنوعی تولید ویدئو هنوز متصل نشده است. '
          'برای تولید واقعی ویدئو باید سرویس هوش مصنوعی و سرور برنامه اضافه شود.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('متوجه شدم'),
          ),
        ],
      ),
    ).then((_) {
      if (mounted) setState(() => _isPreparing = false);
    });
  }

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI Ad Studio'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'ساخت ویدئوی تبلیغاتی با هوش مصنوعی',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'متن یا عکس محصولت را وارد کن و تنظیمات ویدئو را انتخاب کن.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _promptController,
              minLines: 4,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'توضیحات تبلیغ',
                hintText: 'مثلاً یک تبلیغ جذاب برای معرفی محصول من بساز...',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _chooseImage,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(_productImage == null ? 'انتخاب عکس محصول' : 'تغییر عکس محصول'),
            ),
            if (_productImage != null) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(
                  File(_productImage!.path),
                  height: 190,
                  fit: BoxFit.contain,
                ),
              ),
            ],
            const SizedBox(height: 20),
            DropdownButtonFormField<String>(
              value: _language,
              decoration: const InputDecoration(labelText: 'زبان تبلیغ'),
              items: const [
                DropdownMenuItem(value: 'فارسی', child: Text('فارسی')),
                DropdownMenuItem(value: 'English', child: Text('English')),
              ],
              onChanged: (value) => setState(() => _language = value ?? 'فارسی'),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              value: _format,
              decoration: const InputDecoration(labelText: 'قالب ویدئو'),
              items: const [
                DropdownMenuItem(
                  value: 'YouTube افقی (16:9)',
                  child: Text('YouTube افقی (16:9)'),
                ),
                DropdownMenuItem(
                  value: 'Shorts عمودی (9:16)',
                  child: Text('Shorts عمودی (9:16)'),
                ),
              ],
              onChanged: (value) => setState(
                () => _format = value ?? 'YouTube افقی (16:9)',
              ),
            ),
            const SizedBox(height: 16),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.timer_outlined),
              title: Text('مدت ویدئو'),
              trailing: Text('۶۰ ثانیه'),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _isPreparing ? null : _startAdCreation,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('ساخت تبلیغ با هوش مصنوعی'),
            ),
            const SizedBox(height: 16),
            Text(
              'تنظیمات فعلی: $_language • $_format',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
