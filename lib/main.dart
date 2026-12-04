import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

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
        inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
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
  final _keyController = TextEditingController();
  final _picker = ImagePicker();
  XFile? _productImage;
  String _language = 'فارسی';
  String _format = '16:9';
  String _duration = '8';
  bool _isPreparing = false;
  bool _hideKey = true;
  String _status = '';
  String? _videoUrl;

  Future<void> _chooseImage() async {
    final image = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (image != null && mounted) setState(() => _productImage = image);
  }

  Future<void> _startAdCreation() async {
    final apiKey = _keyController.text.trim();
    final prompt = _promptController.text.trim();
    if (apiKey.isEmpty) {
      _message('ابتدا کلید API را وارد کنید.');
      return;
    }
    if (prompt.isEmpty && _productImage == null) {
      _message('توضیح تبلیغ را بنویسید یا عکس محصول را انتخاب کنید.');
      return;
    }

    setState(() {
      _isPreparing = true;
      _videoUrl = null;
      _status = 'در حال ارسال درخواست به Agnes AI...';
    });

    try {
      final fullPrompt = '${_language == 'فارسی' ? 'Create a polished commercial video. Keep any visible text in Persian.' : 'Create a polished commercial video. Keep any visible text in English.'} '
          '${prompt.isEmpty ? 'Create a product advertisement based on the supplied product image.' : prompt} '
          'Professional advertising, clear product focus, smooth camera movement, attractive lighting.';

      final body = <String, dynamic>{
        'model': 'agnes-video-2.5-flash',
        'prompt': fullPrompt,
        'mode': _productImage == null ? 'text' : 'img2video',
        'seconds': _duration,
        'size': '720P',
        'aspect_ratio': _format,
      };

      if (_productImage != null) {
        final bytes = await _productImage!.readAsBytes();
        body['first_frame'] = base64Encode(bytes);
      }

      final createResponse = await http.post(
        Uri.parse('https://apihub.agnes-ai.com/v1/videos'),
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(body),
      ).timeout(const Duration(seconds: 60));

      final createData = jsonDecode(createResponse.body) as Map<String, dynamic>;
      if (createResponse.statusCode < 200 || createResponse.statusCode >= 300) {
        throw Exception(_apiError(createData, createResponse.statusCode));
      }

      final videoId = (createData['video_id'] ?? createData['id'] ?? createData['task_id'])?.toString();
      if (videoId == null || videoId.isEmpty) {
        throw Exception('شناسه ویدئو از سرویس دریافت نشد.');
      }

      final model = 'agnes-video-2.5-flash';
      for (var attempt = 0; attempt < 90; attempt++) {
        if (!mounted) return;
        setState(() => _status = 'در حال ساخت ویدئو... (حدوداً ${attempt * 5} ثانیه)');
        await Future.delayed(const Duration(seconds: 5));
        final pollResponse = await http.get(
          Uri.parse('https://apihub.agnes-ai.com/agnesapi?video_id=${Uri.encodeQueryComponent(videoId)}&model_name=$model'),
          headers: {'Authorization': 'Bearer $apiKey'},
        ).timeout(const Duration(seconds: 40));
        final pollData = jsonDecode(pollResponse.body) as Map<String, dynamic>;
        if (pollResponse.statusCode < 200 || pollResponse.statusCode >= 300) {
          throw Exception(_apiError(pollData, pollResponse.statusCode));
        }
        final status = (pollData['status'] ?? '').toString().toLowerCase();
        if (status == 'completed') {
          final url = pollData['url']?.toString();
          if (url == null || url.isEmpty) throw Exception('ویدئو ساخته شد اما لینک خروجی دریافت نشد.');
          if (mounted) setState(() { _videoUrl = url; _status = 'ویدئو آماده است.'; });
          return;
        }
        if (status == 'failed') {
          throw Exception(pollData['error']?.toString() ?? 'ساخت ویدئو ناموفق بود.');
        }
      }
      throw Exception('ساخت ویدئو بیش از حد طول کشید. بعداً دوباره وضعیت را بررسی کنید.');
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'خطا: ${e.toString().replaceFirst('Exception: ', '')}');
      }
    } finally {
      if (mounted) setState(() => _isPreparing = false);
    }
  }

  String _apiError(Map<String, dynamic> data, int code) {
    return (data['error'] is Map ? (data['error']['message'] ?? data['error']['code']) : data['error'])
            ?.toString() ??
        data['message']?.toString() ??
        'خطای سرویس (HTTP $code)';
  }

  void _message(String value) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> _openVideo() async {
    final url = _videoUrl;
    if (url == null) return;
    final uri = Uri.tryParse(url);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  void dispose() {
    _promptController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('AI Ad Studio'), centerTitle: true),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text('ساخت ویدئوی تبلیغاتی با هوش مصنوعی',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('متن یا عکس محصولت را وارد کن و ویدئوی تبلیغاتی بساز.', textAlign: TextAlign.center),
            const SizedBox(height: 22),
            TextField(
              controller: _keyController,
              obscureText: _hideKey,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'کلید API اگنس',
                hintText: 'کلید را اینجا وارد کن',
                suffixIcon: IconButton(
                  icon: Icon(_hideKey ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _hideKey = !_hideKey),
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Text('کلید فقط در حافظه همین صفحه می‌ماند و داخل APK ذخیره نمی‌شود. APK را با دیگران به اشتراک نگذار.',
              style: TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 18),
            TextField(
              controller: _promptController, minLines: 4, maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'توضیحات تبلیغ',
                hintText: 'مثلاً یک تبلیغ حرفه‌ای برای معرفی محصول من بساز...',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: _isPreparing ? null : _chooseImage,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(_productImage == null ? 'انتخاب عکس محصول' : 'تغییر عکس محصول'),
            ),
            if (_productImage != null) ...[
              const SizedBox(height: 10),
              ClipRRect(borderRadius: BorderRadius.circular(12),
                child: Image.file(File(_productImage!.path), height: 180, fit: BoxFit.contain)),
            ],
            const SizedBox(height: 18),
            DropdownButtonFormField<String>(
              value: _language,
              decoration: const InputDecoration(labelText: 'زبان تبلیغ'),
              items: const [
                DropdownMenuItem(value: 'فارسی', child: Text('فارسی')),
                DropdownMenuItem(value: 'English', child: Text('English')),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _language = v ?? 'فارسی'),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _format,
              decoration: const InputDecoration(labelText: 'قالب ویدئو'),
              items: const [
                DropdownMenuItem(value: '16:9', child: Text('YouTube افقی (16:9)')),
                DropdownMenuItem(value: '9:16', child: Text('Shorts عمودی (9:16)')),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _format = v ?? '16:9'),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _duration,
              decoration: const InputDecoration(labelText: 'مدت کلیپ (نسخه رایگان)'),
              items: const [
                DropdownMenuItem(value: '4', child: Text('۴ ثانیه')),
                DropdownMenuItem(value: '8', child: Text('۸ ثانیه')),
                DropdownMenuItem(value: '12', child: Text('۱۲ ثانیه')),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _duration = v ?? '8'),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _isPreparing ? null : _startAdCreation,
              icon: _isPreparing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome),
              label: Text(_isPreparing ? 'در حال ساخت...' : 'ساخت ویدئو با هوش مصنوعی'),
            ),
            if (_status.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(_status, textAlign: TextAlign.center),
            ],
            if (_videoUrl != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: _openVideo,
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('مشاهده ویدئوی ساخته‌شده'),
              ),
            ],
            const SizedBox(height: 12),
            const Text('مدل رایگان فعلی کلیپ‌های کوتاه ۴ تا ۱۲ ثانیه‌ای با کیفیت 720p می‌سازد. ساخت تبلیغ ۶۰ ثانیه‌ای به ترکیب چند کلیپ نیاز دارد.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}
