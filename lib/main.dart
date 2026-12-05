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
  final _picker = ImagePicker();
  XFile? _productImage;
  String _language = 'فارسی';
  bool _englishUI = false;
  String t(String fa, String en) => _englishUI ? en : fa;
  String _format = '16:9';
  String _duration = '8';
  bool _isPreparing = false;
  bool _stopRequested = false;
  String _status = '';
  String? _videoUrl;

  Future<void> _chooseImage() async {
    try {
      final image = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (image == null || !mounted) return;
      setState(() {
        _productImage = image;
      });
    } catch (e) {
      if (mounted) {
        _message(t('انتخاب عکس ناموفق بود: ${e.toString()}', 'Could not select image: ${e.toString()}'));
      }
    }
  }

  void _newProject() {
    if (_isPreparing) return;
    setState(() {
      _promptController.clear();
      _productImage = null;
      _language = 'فارسی';
      _format = '16:9';
      _duration = '8';
      _status = '';
      _videoUrl = null;
    });
    _message(t('پروژه جدید آماده شد.', 'New project is ready.'));
  }

  void _stopAttempts() {
    if (!_isPreparing) return;
    setState(() {
      _stopRequested = true;
      _status = t('توقف درخواست‌های بعدی؛ درخواست در حال ارسال ممکن است هنوز پاسخ بدهد.', 'Further attempts stopped; an in-flight request may still return.');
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

  Future<void> _startAdCreation() async {
    final prompt = _promptController.text.trim();
    if (prompt.isEmpty && _productImage == null) {
      _message(t('توضیح تبلیغ را بنویسید یا عکس محصول را انتخاب کنید.', 'Enter an ad description or choose a product photo.'));
      return;
    }

    setState(() {
      _stopRequested = false;
      _isPreparing = true;
      _videoUrl = null;
      _status = t('در حال ارسال درخواست به Agnes AI...', 'Sending request to Agnes AI...');
    });

    try {
      final fullPrompt = '${_language == 'فارسی' ? 'Create a polished commercial video. Keep any visible text in Persian.' : 'Create a polished commercial video. Keep any visible text in English.'} '
          '${prompt.isEmpty ? 'Create a product advertisement based on the supplied product image.' : prompt} '
          'Professional advertising, clear product focus, smooth camera movement, attractive lighting.';

      final body = <String, dynamic>{
        'model': 'agnes-video-2.5-flash',
        'prompt': fullPrompt,
        'mode': _productImage == null ? 'text' : 'keyframe',
        'seconds': _duration,
        'size': '720P',
        'n': 1,
      };

      // Agnes derives the output aspect ratio from the input image in keyframe mode.
      // Only send aspect_ratio for text-to-video requests.
      if (_productImage == null) {
        body['aspect_ratio'] = _format;
      }

      if (_productImage != null) {
        final bytes = await _productImage!.readAsBytes();
        body['first_frame'] = base64Encode(bytes);
      }

      late http.Response createResponse;
      late Map<String, dynamic> createData;
      var retry = 0;
      while (true) {
        if (!mounted || _stopRequested) return;
        try {
          createResponse = await http.post(
            Uri.parse('https://ai-ad-studio-api1.hzzd9go9rp.workers.dev/v1/videos'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          ).timeout(const Duration(seconds: 60));
        } catch (e) {
          if (_stopRequested || !mounted) return;
          retry++;
          const retryDelay = Duration(seconds: 5);
          for (var remaining = retryDelay.inSeconds; remaining > 0; remaining--) {
            if (!mounted || _stopRequested) return;
            setState(() => _status = t(
              'ارتباط با سرور برقرار نشد؛ تلاش شماره $retry تا $remaining ثانیه دیگر',
              'Connection failed; retry #$retry in $remaining seconds',
            ));
            if (!await _waitOrStop(const Duration(seconds: 1))) return;
          }
          continue;
        }

        if (!mounted || _stopRequested) return;
        createData = _decodeApiResponse(createResponse);
        if (createResponse.statusCode >= 200 && createResponse.statusCode < 300) {
          break;
        }
        if (!_isQueueFull(createData, createResponse.statusCode)) {
          throw Exception(_apiError(createData, createResponse.statusCode));
        }

        retry++;
        final retryDelay = _retryDelay(createResponse);
        final retryInfo = _retryExplanation(createResponse, retryDelay);
        for (var remaining = retryDelay.inSeconds; remaining > 0; remaining--) {
          if (!mounted || _stopRequested) return;
          setState(() => _status = t(
            '$retryInfo\\nتلاش شماره $retry؛ $remaining ثانیه تا تلاش بعدی',
            '$retryInfo\\nRetry #$retry; $remaining seconds until next attempt',
          ));
          if (!await _waitOrStop(const Duration(seconds: 1))) return;
        }
        if (retryDelay.inSeconds == 0 && !await _waitOrStop(retryDelay)) return;
      }

      final videoId = (createData['video_id'] ?? createData['id'] ?? createData['task_id'])?.toString();
      if (videoId == null || videoId.isEmpty) {
        throw Exception(t('شناسه ویدئو از سرویس دریافت نشد.', 'The service did not return a video ID.'));
      }

      final model = 'agnes-video-2.5-flash';
      var attempt = 0;
      while (true) {
        if (!mounted || _stopRequested) return;
        setState(() => _status = t('در حال ساخت ویدئو... (حدوداً ${attempt * 5} ثانیه)', 'Generating video... (about ${attempt * 5} seconds)'));
        if (!await _waitOrStop(const Duration(seconds: 5))) return;
        final pollResponse = await http.get(
          Uri.parse('https://ai-ad-studio-api1.hzzd9go9rp.workers.dev/agnesapi?video_id=${Uri.encodeQueryComponent(videoId)}&model_name=$model'),
        ).timeout(const Duration(seconds: 40));
        if (!mounted || _stopRequested) return;
        final pollData = _decodeApiResponse(pollResponse);
        if (pollResponse.statusCode == 1015 ||
            pollData['_cloudflare_1015'] == true) {
          final retryDelay = _retryDelay(pollResponse);
          if (mounted) setState(() => _status = t(
            'محدودیت موقت سرور؛ ${retryDelay.inSeconds} ثانیه دیگر دوباره بررسی می‌کنم.',
            'Temporary server limit; checking again in ${retryDelay.inSeconds} seconds.',
          ));
          if (!await _waitOrStop(retryDelay)) return;
          attempt++;
          continue;
        }
        if (pollResponse.statusCode < 200 || pollResponse.statusCode >= 300) {
          throw Exception(_apiError(pollData, pollResponse.statusCode));
        }
        attempt++;
        final status = (pollData['status'] ?? '').toString().toLowerCase();
        if (status == 'completed') {
          final url = (pollData['url'] ?? pollData['video_url'])?.toString();
          if (url == null || url.isEmpty) throw Exception(t('ویدئو ساخته شد اما لینک خروجی دریافت نشد.', 'The video was created but no output link was returned.'));
          if (mounted) setState(() { _videoUrl = url; _status = t('ویدئو آماده است.', 'Video is ready.'); });
          return;
        }
        if (status == 'failed') {
          throw Exception(pollData['error']?.toString() ?? t('ساخت ویدئو ناموفق بود.', 'Video generation failed.'));
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'خطا: ${e.toString().replaceFirst('Exception: ', '')}');
      }
    } finally {
      if (mounted) setState(() => _isPreparing = false);
    }
  }

  Duration _retryDelay(http.Response response) {
    final value = response.headers['retry-after']?.trim();
    if (value == null || value.isEmpty) return const Duration(seconds: 5);
    final seconds = int.tryParse(value);
    if (seconds != null) return Duration(seconds: seconds < 0 ? 0 : seconds);
    try {
      final retryAt = HttpDate.parse(value);
      final difference = retryAt.difference(DateTime.now().toUtc());
      return difference.isNegative ? Duration.zero : difference;
    } catch (_) {
      return const Duration(seconds: 5);
    }
  }

  String _retryExplanation(http.Response response, Duration delay) {
    final data = _decodeApiResponse(response);
    final isCloudflare = response.statusCode == 1015 ||
        data['_cloudflare_1015'] == true;
    final retryAfter = response.headers['retry-after']?.trim();
    final seconds = delay.inSeconds;
    final timeText = seconds >= 60
        ? '${(seconds / 60).floor()} دقیقه و ${seconds % 60} ثانیه'
        : '$seconds ثانیه';

    if (isCloudflare) {
      return 'محدودیت از Cloudflare (خطای 1015) است؛ زمان انتظار: $timeText.';
    }
    if (retryAfter != null && retryAfter.isNotEmpty) {
      final warning = seconds > 300
          ? ' این زمان غیرعادی طولانی است و از پاسخ سرور دریافت شده.'
          : '';
      return 'سرور Agnes هدر Retry-After را فرستاده: $retryAfter؛ زمان انتظار: $timeText.$warning';
    }
    return 'صف یا محدودیت موقت سرویس (HTTP ${response.statusCode})؛ هدر Retry-After ندارد، انتظار پیش‌فرض برنامه ۵ ثانیه است.';
  }

  bool _isQueueFull(Map<String, dynamic> data, int code) {
    final message = jsonEncode(data).toLowerCase();
    return code == 429 ||
        data['_cloudflare_1015'] == true ||
        code == 1015 ||
        message.contains('queue_full') ||
        (message.contains('queue') &&
            (message.contains('full') || message.contains('busy'))) ||
        message.contains('too many requests') ||
        message.contains('server overloaded') ||
        message.contains('capacity_exceeded');
  }

  Map<String, dynamic> _decodeApiResponse(http.Response response) {
    final body = response.body.trim();
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      return <String, dynamic>{'message': decoded.toString()};
    } catch (_) {
      final lower = body.toLowerCase();
      final is1015 = response.statusCode == 1015 ||
          lower.contains('error code: 1015') ||
          lower.contains('cloudflare') && lower.contains('1015');
      return <String, dynamic>{
        '_cloudflare_1015': is1015,
        'message': is1015
            ? 'Cloudflare rate limit (1015)'
            : 'پاسخ سرور JSON معتبر نیست (HTTP ${response.statusCode}).',
      };
    }
  }

  String _apiError(Map<String, dynamic> data, int code) {
    if (data['_cloudflare_1015'] == true || code == 1015) {
      return 'محدودیت Cloudflare (1015): کمی صبر کنید و دوباره تلاش کنید.';
    }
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('AI Ad Studio'), centerTitle: true),
      body: Directionality(
        textDirection: _englishUI ? TextDirection.ltr : TextDirection.rtl,
        child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(t('ساخت ویدئوی تبلیغاتی با هوش مصنوعی', 'Create AI Advertising Video'),
              textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(t('متن یا عکس محصولت را وارد کن و ویدئوی تبلیغاتی بساز.', 'Enter a prompt or product photo to create an ad video.'), textAlign: TextAlign.center),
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
              items: [
                DropdownMenuItem(value: false, child: Text('فارسی')),
                DropdownMenuItem(value: true, child: Text('English')),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _englishUI = v ?? false),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _promptController, minLines: 4, maxLines: 6,
              decoration: InputDecoration(
                labelText: t('توضیحات تبلیغ', 'Ad description'),
                hintText: t('مثلاً یک تبلیغ حرفه‌ای برای معرفی محصول من بساز...', 'For example, create a professional ad for my product...'),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: _isPreparing ? null : _chooseImage,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(_productImage == null ? t('انتخاب عکس محصول', 'Choose product photo') : t('تغییر عکس محصول', 'Change product photo')),
            ),
            if (_productImage != null) ...[
              const SizedBox(height: 10),
              ClipRRect(borderRadius: BorderRadius.circular(12),
                child: Image.file(File(_productImage!.path), height: 180, fit: BoxFit.contain)),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: _isPreparing ? null : () => setState(() { _productImage = null; }),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(t('پاک کردن تصویر', 'Remove image')),
                ),
              ),
            ],
            const SizedBox(height: 18),
            DropdownButtonFormField<String>(
              value: _language,
              decoration: InputDecoration(labelText: t('زبان تبلیغ', 'Ad language')),
              items: const [
                DropdownMenuItem(value: 'فارسی', child: Text('فارسی')),
                DropdownMenuItem(value: 'English', child: Text('English')),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _language = v ?? 'فارسی'),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _format,
              decoration: InputDecoration(labelText: t('نسبت تصویر خروجی', 'Output aspect ratio')),
              items: [
                DropdownMenuItem(value: '16:9', child: Text(t('افقی – YouTube (16:9)', 'Landscape – YouTube (16:9)'))),
                DropdownMenuItem(value: '9:16', child: Text(t('عمودی – Shorts (9:16)', 'Portrait – Shorts (9:16)'))),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _format = v ?? '16:9'),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _duration,
              decoration: InputDecoration(labelText: t('مدت کلیپ (نسخه رایگان)', 'Clip duration (free version)')),
              items: [
                DropdownMenuItem(value: '4', child: Text(t('۴ ثانیه', '4 seconds'))),
                DropdownMenuItem(value: '8', child: Text(t('۸ ثانیه', '8 seconds'))),
                DropdownMenuItem(value: '12', child: Text(t('۱۲ ثانیه', '12 seconds'))),
              ],
              onChanged: _isPreparing ? null : (v) => setState(() => _duration = v ?? '8'),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _isPreparing ? null : _startAdCreation,
              icon: _isPreparing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome),
              label: Text(_isPreparing ? t('در حال ساخت...', 'Generating...') : t('ساخت ویدئو با هوش مصنوعی', 'Generate AI video')),
            ),
            if (_isPreparing) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _stopAttempts,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(t('توقف تکرار درخواست‌ها', 'Stop retries')),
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
            const SizedBox(height: 12),
            Text(t('مدل رایگان فعلی کلیپ‌های کوتاه ۴ تا ۱۲ ثانیه‌ای با کیفیت 720p می‌سازد. ساخت تبلیغ ۶۰ ثانیه‌ای به ترکیب چند کلیپ نیاز دارد.', 'The current free model creates short 4–12 second clips at 720p. A 60-second ad requires combining multiple clips.'),
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
      ),
    );
  }
}
