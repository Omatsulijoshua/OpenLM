import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:gal/gal.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import '../core/haptics.dart';
import '../core/ui.dart';
import '../models/chat_message.dart';
import '../services/media_playback_service.dart';
import '../utils/thought_parser.dart';
import 'attachment_preview.dart';
import 'image_viewer.dart';
import 'thought_disclosure.dart';

class ChatBubble extends StatelessWidget {
  final ChatMessage message;

  const ChatBubble({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Generated Audio Card (Assistant only)
    if (!isUser && message.hasGeneratedAudio) {
      return _buildGeneratedAudioCard(context, isDark);
    }

    // Generated Video Card (Assistant only)
    if (!isUser && message.hasGeneratedVideo) {
      return _buildGeneratedVideoCard(context, isDark);
    }

    // Premium Generated Image Card (Assistant only)
    if (!isUser && message.decodedImageBytes != null) {
      return _buildGeneratedImageCard(context, isDark);
    }

    final visibleContent = message.fileName == null
        ? message.content
        : message.content.split('\n\nAttached file:').first;

    if (isUser) return _buildUser(context, isDark, visibleContent);

    final thoughtParts = splitThoughtTags(_cleanAssistantText(visibleContent));
    final answerContent = thoughtParts.answer.trim();
    return _buildAssistant(context, isDark, thoughtParts, answerContent);
  }

  // ── User: compact neutral bubble on the right ──
  Widget _buildUser(BuildContext context, bool isDark, String text) {
    final maxW = MediaQuery.of(context).size.width * 0.8;
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 14, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (message.decodedImageBytes != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GestureDetector(
              onTap: () => ImageViewer.show(context, message.imageBase64!),
              child: ConstrainedBox(
                constraints:
                    BoxConstraints(maxWidth: maxW * 0.7, maxHeight: 260),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Image.memory(
                    message.decodedImageBytes!,
                    gaplessPlayback: true,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      width: 160,
                      height: 120,
                      color: _userFill(isDark),
                      child: const Center(
                          child: Icon(Icons.broken_image_rounded, size: 24)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (message.fileName != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: AttachmentPreview(
                fileName: message.fileName!,
                fileType: message.fileType,
                fileSize: message.fileSize,
                imageBase64: message.imageBase64,
                imagePath: message.imagePath,
                compact: true,
              ),
            ),
          ),
        if (text.trim().isNotEmpty)
          Container(
            constraints: BoxConstraints(maxWidth: maxW),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: _userFill(isDark),
              borderRadius: BorderRadius.circular(20),
            ),
            child: SelectableText(
              text,
              style: GoogleFonts.inter(
                fontSize: 15.5,
                height: 1.45,
                letterSpacing: -0.1,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
      ]),
    );
  }

  // ── Assistant: full-width text, no bubble, quiet actions underneath ──
  Widget _buildAssistant(BuildContext context, bool isDark,
      ThoughtParts thoughtParts, String answerContent) {
    final muted = Theme.of(context).hintColor;
    final meta = <String>[
      if (message.tokensPerSec != null && message.tokensPerSec! > 0)
        '${message.tokensPerSec!.toStringAsFixed(1)} tok/s',
      if (message.imageGenDurationMs != null && message.imageGenDurationMs! > 0)
        _formatGenTime(message.imageGenDurationMs!),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (thoughtParts.hasThought)
          ThoughtDisclosure(
            thought: thoughtParts.thought,
            durationSeconds: message.thoughtDurationSeconds,
            styleSheet: _thoughtMarkdownStyle(context),
          ),
        if (answerContent.isNotEmpty)
          MarkdownBody(
            data: answerContent,
            selectable: true,
            styleSheet: answerStyle(context),
          ),
        if (message.fileName != null) ...[
          const SizedBox(height: 10),
          AttachmentPreview(
            fileName: message.fileName!,
            fileType: message.fileType,
            fileSize: message.fileSize,
            imageBase64: message.imageBase64,
            imagePath: message.imagePath,
            compact: true,
          ),
        ],
        const SizedBox(height: 4),
        // Nudge left so the copy glyph lines up with the text edge.
        Transform.translate(
            offset: const Offset(-6, 0),
            child: Row(children: [
              if (answerContent.isNotEmpty)
                _CopyButton(text: answerContent, color: muted),
              if (meta.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(meta.join(' · '),
                    style: GoogleFonts.inter(
                        fontSize: 12,
                        color: muted.withValues(alpha: 0.8),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ])),
      ]),
    );
  }

  static Color _userFill(bool isDark) =>
      isDark ? const Color(0xFF1E1E21) : const Color(0xFFF0F0F2);

  /// Answer text style — shared with the streaming reply so text doesn't
  /// shift when generation finishes.
  static MarkdownStyleSheet answerStyle(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = Theme.of(context).colorScheme.onSurface;
    final muted = Theme.of(context).hintColor;
    final base = GoogleFonts.inter(
        fontSize: 15.5, color: color, height: 1.6, letterSpacing: -0.1);
    final codeBlockBg =
        isDark ? const Color(0xFF161618) : const Color(0xFFF3F3F5);

    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: base,
      strong: base.copyWith(fontWeight: FontWeight.w600),
      em: base.copyWith(fontStyle: FontStyle.italic),
      listBullet: base,
      code: GoogleFonts.firaCode(
        fontSize: 13,
        color: color,
        backgroundColor: codeBlockBg,
      ),
      codeblockDecoration: BoxDecoration(
        color: codeBlockBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : Colors.black.withValues(alpha: 0.06),
            width: 0.5),
      ),
      h1: base.copyWith(fontSize: 22, fontWeight: FontWeight.w700, height: 1.3),
      h2: base.copyWith(fontSize: 19, fontWeight: FontWeight.w700, height: 1.3),
      h3: base.copyWith(
          fontSize: 17, fontWeight: FontWeight.w600, height: 1.35),
      pPadding: const EdgeInsets.only(bottom: 2),
      codeblockPadding: const EdgeInsets.all(14),
      blockquote: base.copyWith(color: muted),
      blockquoteDecoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.15)
                : Colors.black.withValues(alpha: 0.15),
            width: 3,
          ),
        ),
      ),
      blockquotePadding: const EdgeInsets.only(left: 14, top: 2, bottom: 2),
    );
  }

  MarkdownStyleSheet _thoughtMarkdownStyle(BuildContext context) {
    final muted = Theme.of(context).hintColor;
    final base = GoogleFonts.inter(fontSize: 13, color: muted, height: 1.4);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: base,
      strong: base.copyWith(fontWeight: FontWeight.w600),
      em: base.copyWith(fontStyle: FontStyle.italic),
      listBullet: base,
      code: GoogleFonts.firaCode(
        fontSize: 11,
        color: muted,
        backgroundColor:
            isDark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
      ),
      codeblockDecoration: BoxDecoration(
        color: isDark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
        borderRadius: BorderRadius.circular(10),
      ),
    );
  }

  String _formatGenTime(int ms) {
    if (ms < 1000) return '${ms}ms';
    if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
    final m = ms ~/ 60000;
    final s = (ms % 60000) ~/ 1000;
    return s > 0 ? '${m}m ${s}s' : '${m}m';
  }

  String _cleanAssistantText(String text) {
    return text
        .replaceAll('<|endoftext|>', '')
        .replaceAll('<|im_end|>', '')
        .replaceAll('<|end|>', '')
        .trim();
  }

  Widget _buildGeneratedImageCard(BuildContext context, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: GestureDetector(
          onTap: () => ImageViewer.show(context, message.imageBase64!),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.82,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
                width: 0.5,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(19),
              child: Stack(
                children: [
                  Image.memory(
                    message.decodedImageBytes!,
                    width: double.infinity,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => Container(
                      height: 150,
                      color: isDark
                          ? const Color(0xFF1C1C1E)
                          : const Color(0xFFF2F2F7),
                      child: const Center(
                          child: Icon(Icons.broken_image_rounded, size: 28)),
                    ),
                  ),
                  // Time elapsed overlay
                  if (message.imageGenDurationMs != null &&
                      message.imageGenDurationMs! > 0)
                    Positioned(
                      bottom: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: Colors.white.withValues(alpha: 0.2),
                              width: 0.5),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.2),
                              blurRadius: 4,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.timer_outlined,
                                size: 10, color: Colors.white),
                            const SizedBox(width: 4),
                            Text(
                              _formatGenTime(message.imageGenDurationMs!),
                              style: GoogleFonts.inter(
                                  fontSize: 10,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGeneratedAudioCard(BuildContext context, bool isDark) {
    final path = message.audioPath!;
    final filename = path.split(RegExp(r'[/\\]')).last;
    final ext = filename.contains('.')
        ? filename.split('.').last.toUpperCase()
        : 'WAV';
    final playback = Get.isRegistered<MediaPlaybackService>()
        ? Get.find<MediaPlaybackService>()
        : null;
    const accent = Color(0xFF8B5CF6);
    final surface = isDark ? const Color(0xFF161619) : const Color(0xFFF6F6F9);
    final border = isDark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.08);
    final muted = Theme.of(context).hintColor;

    String fmtMs(int ms) {
      final secs = (ms / 1000).floor().clamp(0, 36000);
      final m = secs ~/ 60;
      final s = secs % 60;
      return '$m:${s.toString().padLeft(2, '0')}';
    }

    Future<void> saveAudio() async {
      try {
        if (!File(path).existsSync()) {
          showToast('File missing', 'This audio file is no longer on disk.',
              tone: ToastTone.warning);
          return;
        }
        if (Platform.isAndroid) {
          const ch = MethodChannel('com.aichat.ai_chat/model_import');
          await ch.invokeMethod('saveToDownloads', {
            'path': path,
            'name': filename,
          });
          showToast('Saved to Downloads', filename, tone: ToastTone.success);
        } else {
          await Share.shareXFiles([XFile(path)], text: 'OpenLM Generated Audio');
        }
      } catch (e) {
        showToast('Could not save', '$e', tone: ToastTone.error);
      }
    }

    Widget playerRow() {
      if (playback == null) {
        return Row(children: [
          const Icon(Icons.music_note_rounded, color: accent, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(filename,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(fontSize: 13)),
          ),
        ]);
      }
      return Obx(() {
        final isActive = playback.activePath.value == path;
        final isPlaying = isActive && playback.isPlaying.value;
        final pos = isActive ? playback.positionMs.value : 0;
        final dur = isActive ? playback.durationMs.value : 0;
        final sliderVal =
            dur > 0 ? (pos / dur).clamp(0.0, 1.0).toDouble() : 0.0;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Material(
                  color: accent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      Haptics.selectionClick();
                      playback.toggleAudio(path);
                    },
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(
                        isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              message.decodedImageBytes != null
                                  ? 'Offline Riffusion Audio'
                                  : 'Generated Audio',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.inter(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              ext,
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        dur > 0
                            ? '${fmtMs(pos)} / ${fmtMs(dur)}'
                            : (message.imageGenDurationMs != null &&
                                    message.imageGenDurationMs! > 0
                                ? 'Created in ${_formatGenTime(message.imageGenDurationMs!)}'
                                : 'Tap play to listen'),
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: muted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (isActive && dur > 0) ...[
              const SizedBox(height: 4),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 12),
                  activeTrackColor: accent,
                  thumbColor: accent,
                  inactiveTrackColor: accent.withValues(alpha: 0.2),
                ),
                child: Slider(
                  value: sliderVal,
                  onChanged: (v) => playback.seekAudio((v * dur).round()),
                ),
              ),
            ],
          ],
        );
      });
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.86,
          ),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: border, width: 0.8),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (message.decodedImageBytes != null)
                SizedBox(
                  height: 76,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.memory(
                        message.decodedImageBytes!,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
                      Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.08),
                              surface.withValues(alpha: 0.9),
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        left: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.graphic_eq_rounded,
                                  size: 11, color: Colors.white),
                              const SizedBox(width: 4),
                              Text(
                                'SPECTROGRAM',
                                style: GoogleFonts.inter(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.4,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    playerRow(),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        _MediaActionChip(
                          icon: Icons.download_rounded,
                          label: 'Save',
                          onTap: saveAudio,
                        ),
                        const SizedBox(width: 8),
                        _MediaActionChip(
                          icon: Icons.ios_share_rounded,
                          label: 'Share',
                          onTap: () async {
                            if (File(path).existsSync()) {
                              await Share.shareXFiles([XFile(path)]);
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGeneratedVideoCard(BuildContext context, bool isDark) {
    final path = message.videoPath!;
    final isGif = message.mediaType == 'video_gif' ||
        path.toLowerCase().endsWith('.gif');
    const accent = Color(0xFFF97316);
    final surface = isDark ? const Color(0xFF161619) : const Color(0xFFF6F6F9);
    final border = isDark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.08);
    final fileExists = File(path).existsSync();

    Future<void> saveVideo() async {
      try {
        final hasAccess = await Gal.hasAccess();
        if (!hasAccess) {
          final granted = await Gal.requestAccess();
          if (!granted) {
            showToast('Permission needed', 'Grant gallery access to save.',
                tone: ToastTone.warning);
            return;
          }
        }
        if (isGif) {
          if (fileExists) {
            await Gal.putImage(path);
          } else if (message.decodedImageBytes != null) {
            await Gal.putImageBytes(message.decodedImageBytes!);
          }
          showToast('Saved to Gallery', 'Motion clip saved.',
              tone: ToastTone.success);
        } else {
          if (!fileExists) {
            showToast('File missing', 'Video file was removed from storage.',
                tone: ToastTone.warning);
            return;
          }
          await Gal.putVideo(path);
          showToast('Saved to Gallery', 'HD video saved.',
              tone: ToastTone.success);
        }
      } catch (e) {
        showToast('Save failed', '$e', tone: ToastTone.error);
      }
    }

    Future<void> openPlayer() async {
      if (isGif && message.imageBase64 != null) {
        ImageViewer.show(context, message.imageBase64!);
        return;
      }
      if (Get.isRegistered<MediaPlaybackService>()) {
        await Get.find<MediaPlaybackService>().openMediaExternally(path);
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.84,
          ),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: border, width: 0.8),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                onTap: openPlayer,
                child: isGif
                    ? Stack(
                        children: [
                          if (fileExists)
                            Image.file(
                              File(path),
                              width: double.infinity,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            )
                          else if (message.decodedImageBytes != null)
                            Image.memory(
                              message.decodedImageBytes!,
                              width: double.infinity,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            )
                          else
                            Container(
                              height: 180,
                              color: Colors.black12,
                              child: const Center(
                                  child: Icon(Icons.videocam_off_rounded)),
                            ),
                          Positioned(
                            top: 10,
                            left: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.68),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.videocam_rounded,
                                      size: 12, color: accent),
                                  const SizedBox(width: 5),
                                  Text(
                                    'OFFLINE CLIP · GIF',
                                    style: GoogleFonts.inter(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (message.imageGenDurationMs != null &&
                              message.imageGenDurationMs! > 0)
                            Positioned(
                              bottom: 10,
                              right: 10,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  _formatGenTime(message.imageGenDurationMs!),
                                  style: GoogleFonts.inter(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      )
                    : Container(
                        height: 176,
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF1A1D24), Color(0xFF0E1015)],
                          ),
                        ),
                        child: Stack(
                          children: [
                            Positioned(
                              top: 12,
                              left: 12,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 4),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.22),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: accent.withValues(alpha: 0.45),
                                      width: 0.5),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.hd_rounded,
                                        size: 13, color: accent),
                                    const SizedBox(width: 4),
                                    Text(
                                      'HD VIDEO · MP4',
                                      style: GoogleFonts.inter(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 56,
                                    height: 56,
                                    decoration: BoxDecoration(
                                      color: accent,
                                      shape: BoxShape.circle,
                                      boxShadow: [
                                        BoxShadow(
                                          color: accent.withValues(alpha: 0.4),
                                          blurRadius: 18,
                                        ),
                                      ],
                                    ),
                                    child: const Icon(Icons.play_arrow_rounded,
                                        color: Colors.white, size: 34),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    'Tap to play video',
                                    style: GoogleFonts.inter(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white.withValues(alpha: 0.85),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    if (!isGif) ...[
                      _MediaActionChip(
                        icon: Icons.play_arrow_rounded,
                        label: 'Play',
                        onTap: openPlayer,
                      ),
                      const SizedBox(width: 8),
                    ],
                    _MediaActionChip(
                      icon: Icons.download_rounded,
                      label: 'Save',
                      onTap: saveVideo,
                    ),
                    const SizedBox(width: 8),
                    _MediaActionChip(
                      icon: Icons.ios_share_rounded,
                      label: 'Share',
                      onTap: () async {
                        if (fileExists) {
                          await Share.shareXFiles([XFile(path)]);
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MediaActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark
          ? Colors.white.withValues(alpha: 0.08)
          : Colors.black.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon,
                  size: 14,
                  color: Theme.of(context).colorScheme.onSurface),
              const SizedBox(width: 5),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CopyButton extends StatefulWidget {
  final String text;
  final Color color;
  const _CopyButton({required this.text, required this.color});

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    Haptics.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    await Future.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Copy',
      child: InkResponse(
        onTap: _copy,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            child: Icon(
              _copied ? Icons.check_rounded : Icons.content_copy_rounded,
              key: ValueKey(_copied),
              size: 16,
              color: widget.color,
            ),
          ),
        ),
      ),
    );
  }
}
