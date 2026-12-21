import 'dart:async';
import 'dart:io';

import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../../core/theme/app_theme.dart';

/// Reads through authenticated Firebase Storage instead of distributing long-lived
/// bearer download URLs. Temporary files are removed when the viewer closes.
class DreamVideoPlayer extends StatefulWidget {
  const DreamVideoPlayer({super.key, required this.path, this.onViewed});
  final String path;
  final VoidCallback? onViewed;

  @override
  State<DreamVideoPlayer> createState() => _DreamVideoPlayerState();
}

class _DreamVideoPlayerState extends State<DreamVideoPlayer> with WidgetsBindingObserver {
  VideoPlayerController? _controller;
  Directory? _directory;
  bool _loading = true;
  bool _failed = false;
  bool _viewed = false;
  int _loadId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  Future<void> _load() async {
    final id = ++_loadId;
    VideoPlayerController? player;
    Directory? dir;
    try {
      if (kIsWeb) throw UnsupportedError('Local video playback is not supported on web.');
      final bytes = await FirebaseStorage.instance.ref(widget.path).getData(50 * 1024 * 1024);
      if (!mounted || id != _loadId) return;
      if (bytes == null || bytes.isEmpty) throw StateError('Empty video');
      dir = await Directory.systemTemp.createTemp('dream_movie_');
      final file = await File('${dir.path}/dream.mp4').writeAsBytes(bytes, flush: true);
      if (!mounted || id != _loadId) {
        await dir.delete(recursive: true);
        return;
      }
      player = VideoPlayerController.file(file);
      await player.initialize();
      if (!mounted || id != _loadId) {
        await player.dispose();
        await dir.delete(recursive: true);
        return;
      }
      _controller = player;
      _directory = dir;
      player.addListener(_changed);
      setState(() { _loading = false; _failed = false; });
    } catch (_) {
      await player?.dispose();
      try { await dir?.delete(recursive: true); } catch (_) {}
      if (mounted && id == _loadId) setState(() { _loading = false; _failed = true; });
    }
  }

  void _changed() {
    final player = _controller;
    if (!mounted || player == null) return;
    final value = player.value;
    if (!_viewed && value.position > Duration.zero && ModalRoute.of(context)?.isCurrent == true) {
      _viewed = true;
      widget.onViewed?.call();
    }
    setState(() {});
  }

  Future<void> _toggle() async {
    final controller = _controller;
    if (controller == null) return;
    if (controller.value.isPlaying) {
      await controller.pause();
    } else {
      if (controller.value.position >= controller.value.duration) await controller.seekTo(Duration.zero);
      await controller.play();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      final controller = _controller;
      if (controller != null) unawaited(controller.pause());
    }
  }

  Future<void> _cleanUp(VideoPlayerController? controller, Directory? directory) async {
    try { await controller?.dispose(); } catch (_) {}
    try { await directory?.delete(recursive: true); } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loadId++;
    _controller?.removeListener(_changed);
    unawaited(_cleanUp(_controller, _directory));
    super.dispose();
  }

  String _seconds(Duration duration) {
    final s = duration.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final player = _controller;
    if (_loading) return const AspectRatio(aspectRatio: 1, child: Center(child: Column(
      mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(),
        SizedBox(height: 12), Text('Loading your dream movie…')],
    )));
    if (_failed || player == null) return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(kIsWeb ? 'Dream movies can be played in the mobile app.' : 'Video unavailable.'),
      if (!kIsWeb) TextButton(onPressed: () {
        setState(() { _loading = true; _failed = false; });
        unawaited(_load());
      }, child: const Text('Retry')),
    ]));
    final value = player.value;
    if (value.isPlaying && ModalRoute.of(context)?.isCurrent != true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controller == player) unawaited(player.pause());
      });
    }
    if (value.hasError) return const Center(child: Text('Could not play this dream movie.'));
    final ratio = value.aspectRatio > 0 ? value.aspectRatio : 1.0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ClipRRect(borderRadius: BorderRadius.circular(20), child: AspectRatio(
        aspectRatio: ratio, child: Stack(alignment: Alignment.center, fit: StackFit.expand, children: [
          VideoPlayer(player),
          if (!value.isPlaying) Center(child: IconButton.filled(
            tooltip: 'Play dream movie', iconSize: 36, onPressed: _toggle,
            icon: const Icon(Icons.play_arrow_rounded))),
        ]),
      )),
      const SizedBox(height: 8),
      Row(children: [
        IconButton(tooltip: value.isPlaying ? 'Pause' : 'Play', onPressed: _toggle,
          icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow)),
        Expanded(child: VideoProgressIndicator(player, allowScrubbing: true,
          colors: const VideoProgressColors(playedColor: DreamColors.violet))),
        const SizedBox(width: 10),
        Text('${_seconds(value.position)} / ${_seconds(value.duration)}',
          style: const TextStyle(fontSize: 12, color: DreamColors.muted)),
      ]),
    ]);
  }
}
