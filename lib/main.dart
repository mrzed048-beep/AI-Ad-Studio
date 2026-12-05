import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

const _apiBase = 'https://ai-ad-studio-api1.hzzd9go9rp.workers.dev';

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
  bool _englishUI = false;
  String _adLanguage = 'فارسی';
  String _duration = '4';
  bool _isPreparing = false;
  bool _stopRequested = false;
  String _status = '';
  String? _videoUrl;

  String t(String fa, String en) => _englishUI ? en : fa;

  Future<void> _chooseImage() async {
    try {
      final image = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (image == null || !mounted) return;
      setState(() => _productImage = image);
    } catch (e) {
      if (mounted) {
        _message(t('انتخاب عکس ناموفق بود: $e', 'Could not select image: $e'));
      }
    }
  }

  void _newProject() {
    if (_isPreparing) return;
    setState(() {
      _promptController.clear();
      _productImage = null;
      _adLanguage = 'فارسی';
      _duration = '4';
      _status = '';
      _videoUrl = null;
      _stopRequested = false;
    });
  }

  void _stopChecking() {
    if (!_isPreparing) return;
    setState(() {
      _stopRequested = true;
      _status = t(
        'پیگیری متوقف شد؛ این کار ساخت ویدئو در سرور را لغو نمی‌کند.',
        'Status checking stopped; this does not cancel generation on the server.',
      );
    });
  }

  Future<bool> _waitOrStop(Duration duration) async {
    var remaining = duration.inSeconds;
    while (remaining > 0) {
      if (!mounted || _stopRequested) return false;
      await Future.delayed(const Duration(seconds: 1));
      remaining--;
    }
    return mounted && !_stopRequested;
  }

  Map<String, dynamic> _decode(http.Response response) {
    try {
      final value = jsonDecode(response.body);
      if (value is Map<String, dynamic>) return value;
      return {'message': value.toString()};
    } catch (_) {
      return {'message': response.body.trim().isEmpty
          ? 'Empty server response'
          : response.body.trim()};
    }
  }

  String _errorMessage(Map<String, dynamic> data, int statusCode) {
    final error = data['error'];
    if (error is Map) {
      return (error['message'] ?? error['code'] ?? 'HTTP $statusCode').toString();
    }
    return (error ?? data['message'] ?? 'HTTP $statusCode').toString();
  }

  Future<void> _startAdCreation() async {
    final image = _productImage;
    final prompt = _promptController.text.trim();

    if (image == null) {
      _message(t(
        'برای ساخت ویدئو با Magic Hour ابتدا عکس محصول را انتخاب کن.',
        'Choose a product photo first. Magic Hour image-to-video requires an image.',
      ));
      return;
    }
    if (prompt.isEmpty) {
      _message(t('توضیحات تبلیغ را بنویس.', 'Enter an ad description.'));
      return;
    }

    setState(() {
      _stopRequested = false;
      _isPreparing = true;
      _videoUrl = null;
      _status = t('در حال ارسال درخواست به Magic Hour...', 'Sending request to Magic Hour...');
    });

    try {
      final bytes = await image.readAsBytes();
      final languageInstruction = _adLanguage == 'فارسی'
          ? 'Keep any visible text in Persian.'
          : 'Keep any visible text in English.';
      final fullPrompt = 'Create a polished commercial product video. '
          '$languageInstruction $prompt '
          'Professional advertising, preserve the product appearance and details, '
          'smooth camera movement, attractive lighting.';

      // Do not automatically retry this POST: a timeout can happen after the
      // provider has accepted a billable generation request.
      final createResponse = await http.post(
        Uri.parse('$_apiBase/v1/videos'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'title': 'AI Ad Studio product video',
          'prompt': fullPrompt,
          'seconds': _duration,
          'first_frame': base64Encode(bytes),
        }),
      ).timeout(const Duration(seconds: 90));

      if (!mounted) return;
      final createData = _decode(createResponse);
      if (createResponse.statusCode < 200 || createResponse.statusCode >= 300) {
        throw Exception(_errorMessage(createData, createResponse.statusCode));
      }

      final videoId = (createData['video_id'] ?? createData['id'])?.toString();
      if (videoId == null || videoId.isEmpty) {
        throw Exception(t(
          'شناسه ویدئو از Magic Hour دریافت نشد.',
          'Magic Hour did not return a video ID.',
        ));
      }

      var elapsed = 0;
      while (mounted && !_stopRequested) {
        setState(() => _status = t(
          'در حال ساخت ویدئو در Magic Hour... $elapsed ثانیه',
          'Generating video with Magic Hour... $elapsed seconds',
        ));

        if (!await _waitOrStop(const Duration(seconds: 5))) break;

        // The deployed Cloudflare Worker still expects this compatibility parameter;
        // the Magic Hour proxy itself ignores it and looks up the project ID.
        final statusResponse = await http.get(
          Uri.parse('$_apiBase/agnesapi?video_id=${Uri.encodeQueryComponent(videoId)}&model_name=agnes-video-2.5-flash'),
        ).timeout(const Duration(seconds: 45));

        if (!mounted || _stopRequested) break;
        final statusData = _decode(statusResponse);
        if (statusResponse.statusCode < 200 || statusResponse.statusCode >= 300) {
          throw Exception(_errorMessage(statusData, statusResponse.statusCode));
        }

        final status = (statusData['status'] ?? '').toString().toLowerCase();
        if (status == 'completed' || status == 'complete') {
          final url = (statusData['url'] ?? statusData['video_url'])?.toString();
          if (url == null || url.isEmpty) {
            throw Exception(t(
              'ویدئو ساخته شد اما لینک خروجی دریافت نشد.',
              'Video completed but no output link was returned.',
            ));
          }
          setState(() {
            _videoUrl = url;
            _status = t('ویدئو آماده است.', 'Video is ready.');
          });
          return;
        }
        if (status == 'failed' || status == 'error' || status == 'canceled') {
          throw Exception((statusData['error'] ?? t(
            'ساخت ویدئو ناموفق بود.',
            'Video generation failed.',
          )).toString());
        }
        elapsed += 5;
      }

      if (mounted && _stopRequested) {
        setState(() => _status = t(
          'پیگیری متوقف شد؛ ممکن است ویدئو همچنان در Magic Hour در حال ساخت باشد.',
          'Checking stopped; the video may still be generating on Magic Hour.',
        ));
      }
    } on Exception catch (e) {
      if (mounted) {
        final message = e.toString().replaceFirst('Exception: ', '');
        setState(() => _status = t('خطا: $message', 'Error: $message'));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = t(
          'ارتباط قطع شد. اگر درخواست ارسال شده باشد ممکن است ساخت ادامه داشته باشد؛ قبل از تلاش دوباره وضعیت حساب Magic Hour را بررسی کن. ($e)',
          'Connection interrupted. If the request reached the provider, generation may still be running. Check Magic Hour before retrying. ($e)',
        ));
      }
    } finally {
      if (mounted) setState(() => _isPreparing = false);
    }
  }

  void _message(String value) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(value)),
    );
  }

  Future<void> _openVideo() async {
    final url = _videoUrl;
    if (url == null) return;
    final uri = Uri.tryParse(url);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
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
      body: Directionality(
        textDirection: _englishUI ? TextDirection.ltr : TextDirection.rtl,
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                t('ساخت ویدئوی تبلیغاتی با هوش مصنوعی', 'AI Product Video Studio'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                t('عکس محصول و توضیحات تبلیغ را وارد کن.', 'Add a product photo and an ad description.'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 22),
              OutlinedButton.icon(
                onPressed: _isPreparing ? null : _newProject,
                icon: const Icon(Icons.add_circle_outline),
                label: Text(t('پروژه جدید', 'New project')),
              ),
              const SizedBox(height: 18),
              DropdownButtonFormField<bool>(
                value: _englishUI,
                decoration: InputDecoration(labelText: t('زبان محیط برنامه', 'App language')),
                items: const [
                  DropdownMenuItem(value: false, child: Text('فارسی')),
                  DropdownMenuItem(value: true, child: Text('English')),
                ],
                onChanged: _isPreparing
                    ? null
                    : (v) => setState(() => _englishUI = v ?? false),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _promptController,
                minLines: 4,
                maxLines: 6,
                decoration: InputDecoration(
                  labelText: t('توضیحات تبلیغ', 'Ad description'),
                  hintText: t(
                    'مثلاً یک تبلیغ حرفه‌ای برای معرفی محصول من بساز...',
                    'Describe the product video you want...',
                  ),
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _isPreparing ? null : _chooseImage,
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: Text(_productImage == null
                    ? t('انتخاب عکس محصول', 'Choose product photo')
                    : t('تغییر عکس محصول', 'Change product photo')),
              ),
              if (_productImage != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.file(
                    File(_productImage!.path),
                    height: 180,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _isPreparing
                        ? null
                        : () => setState(() => _productImage = null),
                    icon: const Icon(Icons.delete_outline),
                    label: Text(t('پاک کردن تصویر', 'Remove image')),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              DropdownButtonFormField<String>(
                value: _adLanguage,
                decoration: InputDecoration(labelText: t('زبان تبلیغ', 'Ad language')),
                items: const [
                  DropdownMenuItem(value: 'فارسی', child: Text('فارسی')),
                  DropdownMenuItem(value: 'English', child: Text('English')),
                ],
                onChanged: _isPreparing
                    ? null
                    : (v) => setState(() => _adLanguage = v ?? 'فارسی'),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                value: _duration,
                decoration: InputDecoration(labelText: t('مدت ویدئو', 'Video duration')),
                items: [
                  DropdownMenuItem(value: '4', child: Text(t('۴ ثانیه', '4 seconds'))),
                  DropdownMenuItem(value: '8', child: Text(t('۸ ثانیه', '8 seconds'))),
                  DropdownMenuItem(value: '10', child: Text(t('۱۰ ثانیه', '10 seconds'))),
                ],
                onChanged: _isPreparing
                    ? null
                    : (v) => setState(() => _duration = v ?? '4'),
              ),
              const SizedBox(height: 8),
              Text(
                t(
                  'سرویس فعلی Magic Hour از عکس به ویدئو استفاده می‌کند؛ خروجی سرور روی 480p تنظیم شده است. ساخت ویدئو ممکن است اعتبار حساب را مصرف کند.',
                  'Magic Hour image-to-video is active. The server currently requests 480p. Generation may consume account credits.',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _isPreparing ? null : _startAdCreation,
                icon: _isPreparing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(_isPreparing
                    ? t('در حال ساخت...', 'Generating...')
                    : t('ساخت ویدئو با Magic Hour', 'Generate with Magic Hour')),
              ),
              if (_isPreparing) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _stopChecking,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(t('توقف پیگیری وضعیت', 'Stop status checking')),
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                ),
              ],
              if (_status.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(_status, textAlign: TextAlign.center),
              ],
              if (_videoUrl != null) ...[
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: _openVideo,
                  icon: const Icon(Icons.play_circle_outline),
                  label: Text(t('مشاهده ویدئوی ساخته‌شده', 'View generated video')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
