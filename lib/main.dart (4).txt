import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MusicApp());
}

class MusicApp extends StatelessWidget {
  const MusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BatoMuzik',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF030303),
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          secondary: Color(0xFFFF0033),
          surface: Color(0xFF181818),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF030303),
          elevation: 0,
        ),
      ),
      home: const MainShell(),
    );
  }
}

class Song {
  final String id;
  final String title;
  final String artist;
  final String thumb;
  final int durationSec;

  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.thumb,
    required this.durationSec,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'thumb': thumb,
        'durationSec': durationSec,
      };

  factory Song.fromJson(Map<String, dynamic> j) => Song(
        id: j['id'],
        title: j['title'],
        artist: j['artist'],
        thumb: j['thumb'],
        durationSec: j['durationSec'] ?? 0,
      );
}

class UserPlaylist {
  String name;
  List<Song> songs;

  UserPlaylist({required this.name, required this.songs});

  Map<String, dynamic> toJson() => {
        'name': name,
        'songs': songs.map((s) => s.toJson()).toList(),
      };

  factory UserPlaylist.fromJson(Map<String, dynamic> j) => UserPlaylist(
        name: j['name'],
        songs: (j['songs'] as List).map((e) => Song.fromJson(e)).toList(),
      );
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  static const MethodChannel _playerChannel = MethodChannel('com.ali.ytm_player/ytdlp');

  final YoutubeExplode _yt = YoutubeExplode();
  final AudioPlayer _localPlayer = AudioPlayer();
  final SpeechToText _speech = SpeechToText();
  final TextEditingController _searchCtrl = TextEditingController();
  final Random _rng = Random();

  Timer? _suggestDebounce;
  String? _downloadDir;

  int _tabIndex = 0;
  bool _isSearching = false;
  bool _isListening = false;
  bool _isLoadingAudio = false;
  bool _isLoadingRecs = false;
  bool _isImportingPlaylist = false;
  bool _isPlaying = false;
  bool _isPlayingOffline = false;
  bool _isShuffle = false;
  bool _isRepeatOne = false;
  bool _hasCookies = false;
  bool _isSyncingDownloads = false;

  int _positionSec = 0;
  int _durationSec = 0;
  StateSetter? _modalSetter;

  List<Song> _searchResults = [];
  List<String> _suggestions = [];
  List<String> _searchHistory = [];
  List<Song> _recentSongs = [];
  List<Song> _recommendedSongs = [];
  List<Song> _trendingSongs = [];
  List<Song> _newReleaseSongs = [];
  Map<String, int> _playCounts = {};
  List<Song> _likedSongs = [];
  List<Song> _downloadedSongs = [];
  final Set<String> _downloadingIds = {};
  List<UserPlaylist> _playlists = [];

  List<Song> _queue = [];
  int _queueIndex = -1;
  Song? get _currentSong =>
      (_queueIndex >= 0 && _queueIndex < _queue.length) ? _queue[_queueIndex] : null;

  final List<String> _moods = ['Uyku', 'Hüzünlü', 'Enerjik', 'Keyifli', 'Rahatlama'];

  @override
  void initState() {
    super.initState();
    _initApp();

    _localPlayer.positionStream.listen((pos) {
      if (_isPlayingOffline && mounted) {
        setState(() => _positionSec = pos.inSeconds);
        _modalSetter?.call(() {});
      }
    });
    _localPlayer.durationStream.listen((dur) {
      if (_isPlayingOffline && dur != null && mounted) {
        setState(() => _durationSec = dur.inSeconds);
        _modalSetter?.call(() {});
      }
    });
    _localPlayer.playerStateStream.listen((state) {
      if (!_isPlayingOffline) return;
      if (state.processingState == ProcessingState.completed) {
        if (_isRepeatOne) {
          _localPlayer.seek(Duration.zero);
          _localPlayer.play();
        } else {
          _playNext();
        }
      } else if (mounted) {
        final playing = state.playing;
        if (_isPlaying != playing) {
          setState(() => _isPlaying = playing);
          _modalSetter?.call(() {});
          _syncNotification();
        }
      }
    });

    _playerChannel.setMethodCallHandler((call) async {
      if (call.method == 'onMediaAction') {
        final action = call.arguments?.toString() ?? '';
        switch (action) {
          case 'toggle':
            if (_isPlaying) {
              await _pause();
            } else {
              await _resume();
            }
            break;
          case 'play':
            await _resume();
            break;
          case 'pause':
            await _pause();
            break;
          case 'next':
            await _playNext();
            break;
          case 'prev':
            _playPrev();
            break;
        }
      } else if (call.method == 'onPlayerState' && call.arguments is Map) {
        if (_isPlayingOffline) return;
        final args = call.arguments as Map;
        final playing = args['playing'] == true;
        final pos = (args['position'] as num?)?.toInt() ?? 0;
        final dur = (args['duration'] as num?)?.toInt() ?? 0;
        final ended = args['ended'] == true;

        final stateChanged = _isPlaying != playing;
        if (mounted) {
          setState(() {
            _isPlaying = playing;
            _positionSec = pos;
            if (dur > 0) _durationSec = dur;
            if (playing) _isLoadingAudio = false;
          });
          _modalSetter?.call(() {});
        }
        if (stateChanged) _syncNotification();

        if (ended) {
          if (_isRepeatOne) {
            _seekTo(0);
            _resume();
          } else {
            _playNext();
          }
        }
      }
    });
  }

  Future<void> _initApp() async {
    final dir = await getApplicationDocumentsDirectory();
    _downloadDir = '${dir.path}/downloads';
    await Directory(_downloadDir!).create(recursive: true);
    await _loadData();
    await _checkCookies();
    _loadHomeFeeds();
    _syncWifiDownloads();
  }

  @override
  void dispose() {
    _suggestDebounce?.cancel();
    _localPlayer.dispose();
    _yt.close();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _localFilePath(String songId) => '$_downloadDir/$songId.m4a';

  bool _isDownloaded(String songId) {
    if (_downloadDir == null) return false;
    return File(_localFilePath(songId)).existsSync();
  }

  List<Song> get _mostPlayedSongs {
    final list = List<Song>.from(_recentSongs);
    list.sort((a, b) => (_playCounts[b.id] ?? 0).compareTo(_playCounts[a.id] ?? 0));
    return list.where((s) => (_playCounts[s.id] ?? 0) > 0).take(10).toList();
  }

  Future<void> _loadHomeFeeds() async {
    try {
      final popRes = await _yt.search.search('Türkiye en çok dinlenen şarkılar 2026');
      final popList = popRes.take(8).map((v) => Song(
            id: v.id.value,
            title: v.title,
            artist: v.author,
            thumb: v.thumbnails.highResUrl,
            durationSec: v.duration?.inSeconds ?? 0,
          )).toList();
      if (mounted && popList.isNotEmpty) {
        setState(() => _trendingSongs = popList);
      }
    } catch (_) {}

    try {
      final newRes = await _yt.search.search('Yeni çıkan Türkçe şarkılar 2026');
      final newList = newRes.take(8).map((v) => Song(
            id: v.id.value,
            title: v.title,
            artist: v.author,
            thumb: v.thumbnails.highResUrl,
            durationSec: v.duration?.inSeconds ?? 0,
          )).toList();
      if (mounted && newList.isNotEmpty) {
        setState(() => _newReleaseSongs = newList);
      }
    } catch (_) {}
  }

  Future<void> _syncNotification() async {
    final song = _currentSong;
    if (song == null) return;
    try {
      await _playerChannel.invokeMethod('updateNotification', {
        'title': song.title,
        'artist': song.artist,
        'thumb': song.thumb,
        'isPlaying': _isPlaying,
      });
    } catch (_) {}
  }

  Future<void> _checkCookies() async {
    try {
      final has = await _playerChannel.invokeMethod<bool>('hasCookies') ?? false;
      if (mounted) setState(() => _hasCookies = has);
    } catch (_) {}
  }

  Future<void> _openYouTubeLogin() async {
    try {
      final ok = await _playerChannel.invokeMethod<bool>('loginYouTube') ?? false;
      await _checkCookies();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok ? 'YouTube oturumu kaydedildi!' : 'Giriş kaydedilemedi.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Giriş hatası: $e')));
      }
    }
  }

  Future<void> _openSongSearch() async {
    try {
      final launched = await _playerChannel.invokeMethod<bool>('openSongSearch') ?? false;
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Mırıldanma servisi bulunamadı, sözleri sesli söylemek için mikrofon açılıyor...'),
          ),
        );
        _toggleVoiceSearch();
      }
    } catch (_) {
      _toggleVoiceSearch();
    }
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _searchHistory = prefs.getStringList('searchHistory') ?? [];
      final recentRaw = prefs.getString('recentSongs');
      if (recentRaw != null) {
        _recentSongs = (jsonDecode(recentRaw) as List).map((e) => Song.fromJson(e)).toList();
      }
      final countsRaw = prefs.getString('playCounts');
      if (countsRaw != null) {
        final m = jsonDecode(countsRaw) as Map<String, dynamic>;
        _playCounts = m.map((k, v) => MapEntry(k, (v as num).toInt()));
      }
      final likedRaw = prefs.getString('likedSongs');
      if (likedRaw != null) {
        _likedSongs = (jsonDecode(likedRaw) as List).map((e) => Song.fromJson(e)).toList();
      }
      final plRaw = prefs.getString('playlists');
      if (plRaw != null) {
        _playlists = (jsonDecode(plRaw) as List).map((e) => UserPlaylist.fromJson(e)).toList();
      }
      final dlRaw = prefs.getString('downloadedSongs');
      if (dlRaw != null) {
        _downloadedSongs = (jsonDecode(dlRaw) as List)
            .map((e) => Song.fromJson(e))
            .where((s) => _isDownloaded(s.id))
            .toList();
      }
    });

    if (_recentSongs.isNotEmpty) {
      _refreshRecommendations(_recentSongs.first);
    }
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('searchHistory', _searchHistory);
    await prefs.setString('recentSongs', jsonEncode(_recentSongs.map((e) => e.toJson()).toList()));
    await prefs.setString('playCounts', jsonEncode(_playCounts));
    await prefs.setString('likedSongs', jsonEncode(_likedSongs.map((e) => e.toJson()).toList()));
    await prefs.setString('playlists', jsonEncode(_playlists.map((e) => e.toJson()).toList()));
    await prefs.setString('downloadedSongs', jsonEncode(_downloadedSongs.map((e) => e.toJson()).toList()));
  }

  Future<bool> _downloadSingleSong(Song song, {bool showFeedback = false}) async {
    if (_downloadDir == null) return false;
    if (_isDownloaded(song.id)) {
      if (!_downloadedSongs.any((s) => s.id == song.id)) {
        setState(() => _downloadedSongs.insert(0, song));
        _saveData();
      }
      return true;
    }
    if (_downloadingIds.contains(song.id)) return false;

    setState(() => _downloadingIds.add(song.id));
    _modalSetter?.call(() {});

    String? errorMsg;
    final filePath = _localFilePath(song.id);
    final tmpFile = File('$filePath.tmp');

    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(song.id)
          .timeout(const Duration(seconds: 20));

      final audioStreams = manifest.audioOnly;
      if (audioStreams.isEmpty) {
        throw Exception('Ses akışı bulunamadı');
      }

      final mp4Audios = audioStreams.where((s) => s.container.name.toLowerCase() == 'mp4');
      final audioStream = mp4Audios.isNotEmpty
          ? mp4Audios.withHighestBitrate()
          : audioStreams.withHighestBitrate();

      final stream = _yt.videos.streamsClient.get(audioStream);
      final sink = tmpFile.openWrite();
      await for (final chunk in stream) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();

      if (tmpFile.existsSync() && tmpFile.lengthSync() > 15000) {
        final target = File(filePath);
        if (target.existsSync()) target.deleteSync();
        tmpFile.renameSync(filePath);
        errorMsg = null;
      } else {
        if (tmpFile.existsSync()) tmpFile.deleteSync();
        errorMsg = 'Dosya boş indi';
      }
    } catch (e) {
      if (tmpFile.existsSync()) {
        try {
          tmpFile.deleteSync();
        } catch (_) {}
      }
      errorMsg = e.toString();
    }

    if (errorMsg != null) {
      try {
        final nativeErr = await _playerChannel.invokeMethod<String>('downloadAudio', {
          'videoId': song.id,
          'filePath': filePath,
        });
        if (nativeErr == null) errorMsg = null;
      } catch (_) {}
    }

    final ok = errorMsg == null;

    if (mounted) {
      setState(() {
        _downloadingIds.remove(song.id);
        if (ok && !_downloadedSongs.any((s) => s.id == song.id)) {
          _downloadedSongs.insert(0, song);
        }
      });
      _modalSetter?.call(() {});
      if (ok) _saveData();
      if (showFeedback) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok ? '"${song.title}" indirildi.' : 'İndirme hatası: $errorMsg'),
          ),
        );
      }
    }
    return ok;
  }

  Future<void> _syncWifiDownloads() async {
    if (_isSyncingDownloads || _downloadDir == null) return;
    bool onWifi = false;
    try {
      onWifi = await _playerChannel.invokeMethod<bool>('isWifiConnected') ?? false;
    } catch (_) {}
    if (!onWifi) return;

    final pending = <Song>[];
    final seen = <String>{};
    for (final s in _likedSongs) {
      if (!_isDownloaded(s.id) && seen.add(s.id)) pending.add(s);
    }
    for (final pl in _playlists) {
      for (final s in pl.songs) {
        if (!_isDownloaded(s.id) && seen.add(s.id)) pending.add(s);
      }
    }
    if (pending.isEmpty) return;

    _isSyncingDownloads = true;
    try {
      for (final song in pending) {
        final stillWifi = await _playerChannel.invokeMethod<bool>('isWifiConnected') ?? false;
        if (!stillWifi) break;
        await _downloadSingleSong(song);
      }
    } finally {
      _isSyncingDownloads = false;
    }
  }

  void _deleteDownload(Song song) {
    try {
      final f = File(_localFilePath(song.id));
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
    setState(() {
      _downloadedSongs.removeWhere((s) => s.id == song.id);
    });
    _saveData();
  }

  void _confirmDeletePlaylist(int idx) {
    final removedPl = _playlists[idx];
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF212121),
        title: const Text('Listeyi Sil'),
        content: Text('"${removedPl.name}" oynatma listesini silmek istiyor musun?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('İptal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFF0033)),
            onPressed: () {
              Navigator.pop(context);
              setState(() => _playlists.removeAt(idx));
              _saveData();
              ScaffoldMessenger.of(context).clearSnackBars();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('"${removedPl.name}" silindi.'),
                  duration: const Duration(seconds: 3),
                  action: SnackBarAction(
                    label: 'Geri Al',
                    textColor: const Color(0xFFFF0033),
                    onPressed: () {
                      setState(() {
                        final insertAt = idx.clamp(0, _playlists.length);
                        _playlists.insert(insertAt, removedPl);
                      });
                      _saveData();
                    },
                  ),
                ),
              );
            },
            child: const Text('Sil', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  String _extractPlaylistId(String input) {
    final trimmed = input.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.queryParameters['list'] != null) {
      return uri.queryParameters['list']!;
    }
    final match = RegExp(r'[?&]list=([a-zA-Z0-9_-]+)').firstMatch(trimmed);
    if (match != null) return match.group(1)!;
    return trimmed;
  }

  Future<void> _importYoutubePlaylist(String urlOrId) async {
    final playlistId = _extractPlaylistId(urlOrId);
    if (playlistId.isEmpty) return;

    setState(() => _isImportingPlaylist = true);
    try {
      String plTitle = 'YouTube Listesi';
      List<Song> importedSongs = [];

      try {
        final jsonStr = await _playerChannel.invokeMethod<String>(
          'importPlaylist',
          {'playlistId': playlistId},
        );
        if (jsonStr != null && jsonStr.isNotEmpty) {
          final data = jsonDecode(jsonStr) as Map<String, dynamic>;
          plTitle = (data['title']?.toString().trim().isNotEmpty == true)
              ? data['title'].toString().trim()
              : 'YouTube Listesi';
          final rawSongs = (data['songs'] as List?) ?? [];
          importedSongs = rawSongs
              .map((e) => Song.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
        }
      } catch (_) {}

      if (importedSongs.isEmpty) {
        final plInfo = await _yt.playlists.get(playlistId).timeout(const Duration(seconds: 10));
        plTitle = plInfo.title;
        final videos = await _yt.playlists
            .getVideos(plInfo.id)
            .toList()
            .timeout(const Duration(seconds: 12));
        importedSongs = videos
            .map((v) => Song(
                  id: v.id.value,
                  title: v.title,
                  artist: v.author,
                  thumb: v.thumbnails.highResUrl,
                  durationSec: v.duration?.inSeconds ?? 0,
                ))
            .toList();
      }

      if (importedSongs.isEmpty) {
        throw Exception('Liste boş veya erişilemiyor.');
      }

      if (mounted) {
        setState(() {
          _playlists.insert(0, UserPlaylist(name: plTitle, songs: importedSongs));
          _isImportingPlaylist = false;
        });
        _saveData();
        _syncWifiDownloads();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('"$plTitle" (${importedSongs.length} parça) kaydedildi!')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isImportingPlaylist = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Liste aktarılamadı: $e')),
        );
      }
    }
  }

  void _showImportPlaylistDialog() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF212121),
        title: const Text('YouTube Listesi Aktar'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'YouTube / YT Music liste linkini yapıştırın',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('İptal')),
          ElevatedButton(
            onPressed: () {
              final link = ctrl.text.trim();
              if (link.isNotEmpty) {
                Navigator.pop(context);
                _importYoutubePlaylist(link);
              }
            },
            child: const Text('Aktar'),
          ),
        ],
      ),
    );
  }

  void _onSearchChanged(String text) {
    _suggestDebounce?.cancel();
    final q = text.trim();
    if (q.isEmpty) {
      setState(() {
        _suggestions = [];
        _searchResults = [];
      });
      return;
    }
    setState(() => _searchResults = []);
    _suggestDebounce = Timer(const Duration(milliseconds: 220), () {
      _fetchSuggestions(q);
    });
  }

  Future<void> _fetchSuggestions(String query) async {
    try {
      final uri = Uri.parse(
        'https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=tr&q=${Uri.encodeComponent(query)}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        if (decoded is List && decoded.length > 1 && decoded[1] is List) {
          final list = (decoded[1] as List).map((e) => e.toString()).toList();
          if (mounted && _searchCtrl.text.trim() == query) {
            setState(() => _suggestions = list);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _searchSongs(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;

    FocusScope.of(context).unfocus();
    setState(() {
      _isSearching = true;
      _suggestions = [];
      _searchCtrl.text = q;
      _searchHistory.remove(q);
      _searchHistory.insert(0, q);
      if (_searchHistory.length > 15) _searchHistory = _searchHistory.sublist(0, 15);
    });
    _saveData();

    try {
      final results = await _yt.search.search(q);
      final list = results.map((v) {
        return Song(
          id: v.id.value,
          title: v.title,
          artist: v.author,
          thumb: v.thumbnails.highResUrl,
          durationSec: v.duration?.inSeconds ?? 0,
        );
      }).toList();
      if (mounted) {
        setState(() {
          _searchResults = list;
          _isSearching = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSearching = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('İnternet bağlantısı yok veya arama hatası oluştu.')),
        );
      }
    }
  }

  Future<List<Song>> _fetchRelatedSongs(Song seed) async {
    try {
      final video = await _yt.videos.get(seed.id);
      final related = await _yt.videos.getRelatedVideos(video);
      if (related != null && related.isNotEmpty) {
        return related
            .where((v) => v.id.value != seed.id)
            .take(12)
            .map((v) => Song(
                  id: v.id.value,
                  title: v.title,
                  artist: v.author,
                  thumb: v.thumbnails.highResUrl,
                  durationSec: v.duration?.inSeconds ?? 0,
                ))
            .toList();
      }
    } catch (_) {}

    try {
      final query = seed.artist.isNotEmpty ? '${seed.artist} şarkıları' : seed.title;
      final res = await _yt.search.search(query);
      return res
          .where((v) => v.id.value != seed.id)
          .take(10)
          .map((v) => Song(
                id: v.id.value,
                title: v.title,
                artist: v.author,
                thumb: v.thumbnails.highResUrl,
                durationSec: v.duration?.inSeconds ?? 0,
              ))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _refreshRecommendations(Song seed) async {
    if (_isLoadingRecs) return;
    setState(() => _isLoadingRecs = true);
    final recs = await _fetchRelatedSongs(seed);
    if (mounted) {
      setState(() {
        if (recs.isNotEmpty) _recommendedSongs = recs;
        _isLoadingRecs = false;
      });
    }
  }

  Future<void> _toggleVoiceSearch() async {
    if (_isListening) {
      await _speech.stop();
      setState(() => _isListening = false);
      return;
    }

    final status = await Permission.microphone.request();
    if (!status.isGranted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sesli arama için mikrofon izni gerekli.')),
        );
      }
      return;
    }

    final available = await _speech.initialize(
      onStatus: (s) {
        if (s == 'done' || s == 'notListening') {
          if (mounted) setState(() => _isListening = false);
        }
      },
      onError: (_) {
        if (mounted) setState(() => _isListening = false);
      },
    );

    if (available) {
      setState(() => _isListening = true);
      _speech.listen(
        localeId: 'tr_TR',
        onResult: (res) {
          setState(() => _searchCtrl.text = res.recognizedWords);
          if (res.finalResult && res.recognizedWords.trim().isNotEmpty) {
            setState(() => _isListening = false);
            _searchSongs(res.recognizedWords);
          }
        },
      );
    }
  }

  Future<void> _playQueue(List<Song> songs, int index) async {
    if (index < 0 || index >= songs.length) return;
    final song = songs[index];
    final downloaded = _isDownloaded(song.id);

    setState(() {
      _queue = List.from(songs);
      _queueIndex = index;
      _isLoadingAudio = !downloaded;
      _isPlaying = false;
      _isPlayingOffline = downloaded;
      _positionSec = 0;
      _durationSec = song.durationSec;
      _playCounts[song.id] = (_playCounts[song.id] ?? 0) + 1;
    });
    _modalSetter?.call(() {});

    _recentSongs.removeWhere((s) => s.id == song.id);
    _recentSongs.insert(0, song);
    if (_recentSongs.length > 30) _recentSongs = _recentSongs.sublist(0, 30);
    _saveData();
    _refreshRecommendations(song);

    if (downloaded) {
      try {
        await _playerChannel.invokeMethod('stopWebView');
        await _localPlayer.setFilePath(_localFilePath(song.id));
        await _localPlayer.play();
        if (mounted) {
          setState(() {
            _isPlaying = true;
            _isLoadingAudio = false;
          });
          _modalSetter?.call(() {});
        }
        await _syncNotification();
      } catch (e) {
        if (mounted) {
          setState(() => _isLoadingAudio = false);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Çevrimdışı çalma hatası: $e')));
        }
      }
    } else {
      try {
        await _localPlayer.stop();
        await _playerChannel.invokeMethod('playVideo', {
          'videoId': song.id,
          'title': song.title,
          'artist': song.artist,
          'thumb': song.thumb,
        });
      } catch (e) {
        if (mounted) {
          setState(() => _isLoadingAudio = false);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Hata: $e')));
        }
      }
    }
  }

  Future<void> _pause() async {
    if (_isPlayingOffline) {
      await _localPlayer.pause();
    } else {
      await _playerChannel.invokeMethod('pause');
    }
    if (mounted) setState(() => _isPlaying = false);
    _modalSetter?.call(() {});
    _syncNotification();
  }

  Future<void> _resume() async {
    if (_isPlayingOffline) {
      await _localPlayer.play();
    } else {
      await _playerChannel.invokeMethod('resume');
    }
    if (mounted) setState(() => _isPlaying = true);
    _modalSetter?.call(() {});
    _syncNotification();
  }

  Future<void> _seekTo(int seconds) async {
    if (_isPlayingOffline) {
      await _localPlayer.seek(Duration(seconds: seconds));
    } else {
      await _playerChannel.invokeMethod('seekTo', {'seconds': seconds});
    }
    if (mounted) setState(() => _positionSec = seconds);
    _modalSetter?.call(() {});
  }

  Future<void> _playNext() async {
    if (_queue.isEmpty) return;

    if (_isShuffle && _queue.length > 1) {
      int nextIdx = _rng.nextInt(_queue.length);
      if (nextIdx == _queueIndex) nextIdx = (nextIdx + 1) % _queue.length;
      await _playQueue(_queue, nextIdx);
      return;
    }

    if (_queueIndex + 1 < _queue.length) {
      await _playQueue(_queue, _queueIndex + 1);
      return;
    }

    final current = _currentSong;
    if (current == null) return;
    setState(() => _isLoadingAudio = true);
    final related = await _fetchRelatedSongs(current);
    final existingIds = _queue.map((e) => e.id).toSet();
    final fresh = related.where((s) => !existingIds.contains(s.id)).toList();

    if (fresh.isNotEmpty) {
      final newQueue = [..._queue, ...fresh];
      await _playQueue(newQueue, _queue.length);
    } else if (related.isNotEmpty) {
      await _playQueue(related, 0);
    } else {
      if (mounted) setState(() => _isLoadingAudio = false);
    }
  }

  void _playPrev() {
    if (_queue.isEmpty) return;
    if (_queueIndex - 1 >= 0) {
      _playQueue(_queue, _queueIndex - 1);
    }
  }

  bool _isLiked(Song song) => _likedSongs.any((s) => s.id == song.id);

  void _toggleLike(Song song) {
    final already = _isLiked(song);
    setState(() {
      if (already) {
        _likedSongs.removeWhere((s) => s.id == song.id);
      } else {
        _likedSongs.insert(0, song);
      }
    });
    _saveData();
    if (!already) {
      _syncWifiDownloads();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Beğendiğim müzikler listesine kaydedildi.'), duration: Duration(seconds: 2)),
      );
    }
  }

  void _showCreatePlaylistDialog({Song? autoAddSong}) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF212121),
        title: const Text('Yeni Oynatma Listesi'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Grup / liste adı girin'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('İptal')),
          ElevatedButton(
            onPressed: () {
              final name = ctrl.text.trim();
              if (name.isNotEmpty) {
                setState(() {
                  _playlists.add(UserPlaylist(
                    name: name,
                    songs: autoAddSong != null ? [autoAddSong] : [],
                  ));
                });
                _saveData();
                _syncWifiDownloads();
                Navigator.pop(context);
                if (autoAddSong != null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('"$name" listesine kaydedildi.')),
                  );
                }
              }
            },
            child: const Text('Oluştur'),
          ),
        ],
      ),
    );
  }

  void _showAddToPlaylistSheet(Song song) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF181818),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final downloaded = _isDownloaded(song.id);
          final downloading = _downloadingIds.contains(song.id);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Kitaplığa Ekle / İndir',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: Icon(
                      downloaded ? Icons.download_done : Icons.download,
                      color: downloaded ? Colors.greenAccent : Colors.white,
                    ),
                    title: Text(
                      downloaded
                          ? 'İndirildi (Çevrimdışı hazır)'
                          : (downloading ? 'İndiriliyor...' : 'Cihaza İndir'),
                    ),
                    onTap: downloaded || downloading
                        ? null
                        : () {
                            Navigator.pop(context);
                            _downloadSingleSong(song, showFeedback: true);
                          },
                  ),
                  ListTile(
                    leading: Icon(
                      _isLiked(song) ? Icons.thumb_up : Icons.thumb_up_outlined,
                      color: _isLiked(song) ? const Color(0xFFFF0033) : Colors.white,
                    ),
                    title: const Text('Beğendiğim müzikler'),
                    trailing: Icon(
                      _isLiked(song) ? Icons.check_circle : Icons.circle_outlined,
                      color: _isLiked(song) ? Colors.white : Colors.white38,
                    ),
                    onTap: () {
                      _toggleLike(song);
                      setSheetState(() {});
                    },
                  ),
                  const Divider(color: Colors.white12),
                  ..._playlists.map((pl) {
                    final exists = pl.songs.any((s) => s.id == song.id);
                    return ListTile(
                      leading: const Icon(Icons.queue_music, color: Colors.white70),
                      title: Text(pl.name),
                      subtitle: Text('${pl.songs.length} parça', style: const TextStyle(color: Colors.white54)),
                      trailing: Icon(
                        exists ? Icons.check_circle : Icons.circle_outlined,
                        color: exists ? Colors.white : Colors.white38,
                      ),
                      onTap: () {
                        setState(() {
                          if (exists) {
                            pl.songs.removeWhere((s) => s.id == song.id);
                          } else {
                            pl.songs.add(song);
                          }
                        });
                        _saveData();
                        if (!exists) {
                          _syncWifiDownloads();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('"${pl.name}" listesine kaydedildi.'),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                        setSheetState(() {});
                      },
                    );
                  }),
                  ListTile(
                    leading: const Icon(Icons.add_circle_outline, color: Colors.white),
                    title: const Text('Yeni grup / liste oluştur'),
                    onTap: () {
                      Navigator.pop(context);
                      _showCreatePlaylistDialog(autoAddSong: song);
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<String> _fetchLyrics(Song song) async {
    final cleanTitle = song.title
        .replaceAll(RegExp(r'\(.*?\)|\[.*?\]|Official Video|Official Audio|Lyrics|Müzik Videosu', caseSensitive: false), '')
        .trim();
    try {
      final uri = Uri.parse('https://lrclib.net/api/search?q=${Uri.encodeComponent(cleanTitle)}');
      final res = await http.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final list = jsonDecode(utf8.decode(res.bodyBytes)) as List;
        for (final item in list) {
          final plain = item['plainLyrics']?.toString().trim() ?? '';
          if (plain.isNotEmpty) return plain;
        }
      }
    } catch (_) {}
    return 'Bu şarkı için söz bulunamadı.';
  }

  void _showLyricsSheet(Song song) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF2B0E11),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (ctx, scrollCtrl) => Column(
          children: [
            const SizedBox(height: 10),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white38, borderRadius: BorderRadius.circular(2))),
            ListTile(
              leading: _songThumb(song.thumb, size: 44),
              title: Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70)),
              trailing: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
            const Divider(color: Colors.white12),
            Expanded(
              child: FutureBuilder<String>(
                future: _fetchLyrics(song),
                builder: (_, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator(color: Colors.white));
                  }
                  final text = snap.data ?? 'Şarkı sözü bulunamadı.';
                  return ListView(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.all(22),
                    children: [
                      Text(
                        text,
                        style: const TextStyle(fontSize: 20, height: 1.7, fontWeight: FontWeight.w600, color: Colors.white),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<List<Map<String, String>>> _fetchComments(Song song) async {
    try {
      final video = await _yt.videos.get(song.id).timeout(const Duration(seconds: 8));
      final comments = await _yt.videos.comments.getComments(video).timeout(const Duration(seconds: 10));
      if (comments == null) return [];
      return comments.take(30).map((c) => {
            'author': c.author,
            'text': c.text,
            'likes': c.likeCount.toString(),
          }).toList();
    } catch (_) {
      return [];
    }
  }

  void _showCommentsSheet(Song song) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF181818),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        minChildSize: 0.45,
        maxChildSize: 0.92,
        expand: false,
        builder: (ctx, scrollCtrl) => Column(
          children: [
            const SizedBox(height: 10),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white38, borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Yorumlar', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                ],
              ),
            ),
            const Divider(color: Colors.white12, height: 1),
            Expanded(
              child: FutureBuilder<List<Map<String, String>>>(
                future: _fetchComments(song),
                builder: (_, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator(color: Colors.white));
                  }
                  final list = snap.data ?? [];
                  if (list.isEmpty) {
                    return const Center(child: Text('Yorum bulunamadı.', style: TextStyle(color: Colors.white54)));
                  }
                  return ListView.separated(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.all(14),
                    itemCount: list.length,
                    separatorBuilder: (_, __) => const Divider(color: Colors.white10),
                    itemBuilder: (_, i) {
                      final c = list[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    c['author'] ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w600),
                                  ),
                                ),
                                Row(
                                  children: [
                                    const Icon(Icons.thumb_up_outlined, size: 13, color: Colors.white54),
                                    const SizedBox(width: 4),
                                    Text(c['likes'] ?? '0', style: const TextStyle(color: Colors.white54, fontSize: 12)),
                                  ],
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(c['text'] ?? '', style: const TextStyle(fontSize: 14, color: Colors.white)),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playerActionPill({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: active ? Colors.white : const Color(0xFF262626),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: active ? Colors.black : Colors.white),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: active ? Colors.black : Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _songThumb(String url, {double size = 52}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          color: const Color(0xFF262626),
          child: const Icon(Icons.music_note, color: Colors.white54),
        ),
      ),
    );
  }

  void _openFullPlayer() {
    if (_currentSong == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF140709),
      builder: (_) => StatefulBuilder(
        builder: (context, setModalState) {
          _modalSetter = setModalState;
          final song = _currentSong!;
          final maxSec = _durationSec > 0 ? _durationSec.toDouble() : 1.0;
          final downloaded = _isDownloaded(song.id);
          final downloading = _downloadingIds.contains(song.id);

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.keyboard_arrow_down, size: 32),
                        onPressed: () => Navigator.pop(context),
                      ),
                      Text(
                        _isPlayingOffline ? 'BatoMuzik • Çevrimdışı' : 'BatoMuzik',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      IconButton(
                        icon: const Icon(Icons.more_vert),
                        onPressed: () => _showAddToPlaylistSheet(song),
                      ),
                    ],
                  ),
                  const Spacer(),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.network(
                      song.thumb,
                      width: 300,
                      height: 300,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 300,
                        height: 300,
                        color: const Color(0xFF262626),
                        child: const Icon(Icons.music_note, size: 96, color: Colors.white38),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70, fontSize: 15),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 42,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        _playerActionPill(
                          icon: _isLiked(song) ? Icons.thumb_up : Icons.thumb_up_outlined,
                          label: _isLiked(song) ? 'Beğenildi' : 'Beğen',
                          active: _isLiked(song),
                          onTap: () {
                            _toggleLike(song);
                            setModalState(() {});
                          },
                        ),
                        const SizedBox(width: 10),
                        _playerActionPill(
                          icon: Icons.lyrics_outlined,
                          label: 'Şarkı Sözleri',
                          onTap: () => _showLyricsSheet(song),
                        ),
                        const SizedBox(width: 10),
                        _playerActionPill(
                          icon: Icons.comment_outlined,
                          label: 'Yorumlar',
                          onTap: () => _showCommentsSheet(song),
                        ),
                        const SizedBox(width: 10),
                        _playerActionPill(
                          icon: downloaded ? Icons.download_done : Icons.download,
                          label: downloaded ? 'İndirildi' : (downloading ? 'İndiriliyor...' : 'İndir'),
                          active: downloaded,
                          onTap: () {
                            if (!downloaded && !downloading) {
                              _downloadSingleSong(song, showFeedback: true);
                            }
                          },
                        ),
                        const SizedBox(width: 10),
                        _playerActionPill(
                          icon: Icons.playlist_add,
                          label: 'Ekle',
                          onTap: () => _showAddToPlaylistSheet(song),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Slider(
                    value: _positionSec.clamp(0, maxSec.toInt()).toDouble(),
                    max: maxSec,
                    activeColor: Colors.white,
                    inactiveColor: Colors.white24,
                    onChanged: (v) => _seekTo(v.toInt()),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_fmt(Duration(seconds: _positionSec)),
                          style: const TextStyle(fontSize: 12, color: Colors.white70)),
                      Text(_fmt(Duration(seconds: _durationSec)),
                          style: const TextStyle(fontSize: 12, color: Colors.white70)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: Icon(Icons.shuffle, color: _isShuffle ? Colors.white : Colors.white54),
                        onPressed: () {
                          setState(() => _isShuffle = !_isShuffle);
                          setModalState(() {});
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.skip_previous, size: 40),
                        onPressed: () {
                          _playPrev();
                          setModalState(() {});
                        },
                      ),
                      CircleAvatar(
                        radius: 34,
                        backgroundColor: Colors.white,
                        child: _isLoadingAudio
                            ? const SizedBox(
                                width: 26,
                                height: 26,
                                child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.black),
                              )
                            : IconButton(
                                icon: Icon(
                                  _isPlaying ? Icons.pause : Icons.play_arrow,
                                  color: Colors.black,
                                  size: 36,
                                ),
                                onPressed: () => _isPlaying ? _pause() : _resume(),
                              ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.skip_next, size: 40),
                        onPressed: () {
                          _playNext();
                          setModalState(() {});
                        },
                      ),
                      IconButton(
                        icon: Icon(
                          _isRepeatOne ? Icons.repeat_one : Icons.repeat,
                          color: _isRepeatOne ? Colors.white : Colors.white54,
                        ),
                        onPressed: () {
                          setState(() => _isRepeatOne = !_isRepeatOne);
                          setModalState(() {});
                        },
                      ),
                    ],
                  ),
                  const Spacer(),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() => _modalSetter = null);
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _showAddSongToPlaylistSearch(List<Song> targetSongs, String listTitle, StateSetter setInner) {
    final ctrl = TextEditingController();
    List<Song> results = [];
    bool loading = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141414),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.78,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ctrl,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: '"$listTitle" listesine şarkı ara...',
                            filled: true,
                            fillColor: const Color(0xFF242424),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(24),
                              borderSide: BorderSide.none,
                            ),
                            prefixIcon: const Icon(Icons.search),
                          ),
                          onSubmitted: (q) async {
                            if (q.trim().isEmpty) return;
                            setSheet(() => loading = true);
                            try {
                              final res = await _yt.search.search(q.trim());
                              setSheet(() {
                                results = res.take(15).map((v) => Song(
                                      id: v.id.value,
                                      title: v.title,
                                      artist: v.author,
                                      thumb: v.thumbnails.highResUrl,
                                      durationSec: v.duration?.inSeconds ?? 0,
                                    )).toList();
                                loading = false;
                              });
                            } catch (_) {
                              setSheet(() => loading = false);
                            }
                          },
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                if (loading)
                  const Expanded(child: Center(child: CircularProgressIndicator(color: Colors.white)))
                else
                  Expanded(
                    child: ListView.builder(
                      itemCount: results.length,
                      itemBuilder: (_, i) {
                        final s = results[i];
                        final exists = targetSongs.any((e) => e.id == s.id);
                        return ListTile(
                          leading: _songThumb(s.thumb, size: 48),
                          title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white60, fontSize: 12)),
                          trailing: IconButton(
                            icon: Icon(
                              exists ? Icons.check_circle : Icons.add_circle_outline,
                              color: exists ? Colors.greenAccent : Colors.white,
                            ),
                            onPressed: exists
                                ? null
                                : () {
                                    setState(() => targetSongs.add(s));
                                    setInner(() {});
                                    setSheet(() {});
                                    _saveData();
                                    _syncWifiDownloads();
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('"$listTitle" listesine kaydedildi.'),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                  },
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openPlaylistDetail(String title, List<Song> songs, {bool isDownloads = false}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StatefulBuilder(
          builder: (ctx, setInner) => Scaffold(
            appBar: AppBar(
              title: Text(title),
              actions: [
                if (!isDownloads)
                  IconButton(
                    icon: const Icon(Icons.add),
                    tooltip: 'Şarkı Ekle',
                    onPressed: () => _showAddSongToPlaylistSearch(songs, title, setInner),
                  ),
              ],
            ),
            body: songs.isEmpty
                ? Center(
                    child: Text(
                      isDownloads
                          ? 'Henüz indirilen şarkı yok.\nWi-Fi\'ye bağlıyken kitaplıktaki şarkılar otomatik indirilir.'
                          : 'Bu listede henüz şarkı yok.\nSağ üstteki + butonundan şarkı ekleyebilirsin.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white54),
                    ),
                  )
                : Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: Colors.black,
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                ),
                                onPressed: () {
                                  setState(() => _isShuffle = false);
                                  _playQueue(songs, 0);
                                  _openFullPlayer();
                                },
                                icon: const Icon(Icons.play_arrow),
                                label: const Text('Oynat', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(color: Colors.white38),
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                ),
                                onPressed: () {
                                  final shuffled = List<Song>.from(songs)..shuffle(_rng);
                                  setState(() => _isShuffle = true);
                                  _playQueue(shuffled, 0);
                                  _openFullPlayer();
                                },
                                icon: const Icon(Icons.shuffle),
                                label: const Text('Karışık Çal', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          itemCount: songs.length,
                          itemBuilder: (_, i) {
                            final s = songs[i];
                            final dl = _isDownloaded(s.id);
                            return ListTile(
                              leading: _songThumb(s.thumb, size: 52),
                              title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Row(
                                children: [
                                  if (dl) ...[
                                    const Icon(Icons.download_done, size: 14, color: Colors.greenAccent),
                                    const SizedBox(width: 4),
                                  ],
                                  Expanded(
                                    child: Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ),
                                ],
                              ),
                              onTap: () {
                                _playQueue(songs, i);
                                _openFullPlayer();
                              },
                              trailing: IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.white54),
                                onPressed: () {
                                  if (isDownloads) {
                                    _deleteDownload(s);
                                  } else {
                                    setState(() => songs.removeAt(i));
                                    _saveData();
                                  }
                                  setInner(() {});
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildHorizontalSongSection(String title, List<Song> songs) {
    if (songs.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        SizedBox(
          height: 168,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: songs.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final s = songs[i];
              return GestureDetector(
                onTap: () => _playQueue(songs, i),
                child: SizedBox(
                  width: 126,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.network(
                          s.thumb,
                          width: 126,
                          height: 126,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            width: 126,
                            height: 126,
                            color: const Color(0xFF262626),
                            child: const Icon(Icons.music_note, color: Colors.white54),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: Colors.white60)),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildHomeTab() {
    final mostPlayed = _mostPlayedSongs;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              const CircleAvatar(
                radius: 14,
                backgroundColor: Color(0xFFFF0033),
                child: Icon(Icons.play_arrow, color: Colors.white, size: 18),
              ),
              const SizedBox(width: 10),
              const Text('BatoMuzik', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const Spacer(),
              TextButton.icon(
                onPressed: _openYouTubeLogin,
                icon: Icon(
                  _hasCookies ? Icons.verified_user : Icons.login,
                  size: 18,
                  color: _hasCookies ? Colors.greenAccent : const Color(0xFFFF0033),
                ),
                label: Text(
                  _hasCookies ? 'Oturum Açık' : 'Giriş Yap',
                  style: TextStyle(
                    color: _hasCookies ? Colors.greenAccent : Colors.white,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _moods.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => ActionChip(
                backgroundColor: const Color(0xFF1F1F1F),
                side: BorderSide.none,
                label: Text(_moods[i], style: const TextStyle(color: Colors.white)),
                onPressed: () {
                  setState(() => _tabIndex = 1);
                  _searchSongs('${_moods[i]} müzikleri');
                },
              ),
            ),
          ),
          _buildHorizontalSongSection('En Çok Dinlediklerin', mostPlayed),
          _buildHorizontalSongSection('Çok Dinlenenler', _trendingSongs),
          _buildHorizontalSongSection('Yeni Çıkanlar', _newReleaseSongs),
          if (_recommendedSongs.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('Senin İçin Önerilenler', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            ..._recommendedSongs.asMap().entries.map((entry) {
              final i = entry.key;
              final s = entry.value;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: _songThumb(s.thumb, size: 52),
                title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 13)),
                onTap: () => _playQueue(_recommendedSongs, i),
                trailing: IconButton(
                  icon: const Icon(Icons.more_vert),
                  onPressed: () => _showAddToPlaylistSheet(s),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchTab() {
    final queryText = _searchCtrl.text.trim().toLowerCase();
    final matchingHistory = queryText.isEmpty
        ? _searchHistory
        : _searchHistory.where((h) => h.toLowerCase().contains(queryText)).toList();

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF1F1F1F),
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: TextField(
                      controller: _searchCtrl,
                      textInputAction: TextInputAction.search,
                      onChanged: _onSearchChanged,
                      onSubmitted: _searchSongs,
                      decoration: InputDecoration(
                        hintText: _isListening ? 'Dinleniyor...' : 'Aramak için yazın',
                        border: InputBorder.none,
                        prefixIcon: const Icon(Icons.search, color: Colors.white70),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close, color: Colors.white70),
                                onPressed: () {
                                  setState(() {
                                    _searchCtrl.clear();
                                    _searchResults.clear();
                                    _suggestions.clear();
                                  });
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                CircleAvatar(
                  backgroundColor: _isListening ? const Color(0xFFFF0033) : const Color(0xFF1F1F1F),
                  child: IconButton(
                    icon: Icon(_isListening ? Icons.mic : Icons.mic_none, color: Colors.white),
                    tooltip: 'Sesli Arama',
                    onPressed: _toggleVoiceSearch,
                  ),
                ),
                const SizedBox(width: 6),
                CircleAvatar(
                  backgroundColor: const Color(0xFF1F1F1F),
                  child: IconButton(
                    icon: const Icon(Icons.graphic_eq, color: Colors.white),
                    tooltip: 'Melodi / Şarkı Tanıma',
                    onPressed: _openSongSearch,
                  ),
                ),
              ],
            ),
          ),
          if (_isSearching)
            const Expanded(child: Center(child: CircularProgressIndicator(color: Colors.white)))
          else if (_searchResults.isNotEmpty)
            Expanded(
              child: ListView.builder(
                itemCount: _searchResults.length,
                itemBuilder: (_, i) {
                  final s = _searchResults[i];
                  return ListTile(
                    leading: _songThumb(s.thumb, size: 54),
                    title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      '${s.artist} • ${_fmt(Duration(seconds: s.durationSec))}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white60, fontSize: 13),
                    ),
                    onTap: () => _playQueue(_searchResults, i),
                    trailing: IconButton(
                      icon: const Icon(Icons.more_vert),
                      onPressed: () => _showAddToPlaylistSheet(s),
                    ),
                  );
                },
              ),
            )
          else if (_suggestions.isNotEmpty || matchingHistory.isNotEmpty)
            Expanded(
              child: ListView(
                children: [
                  ...matchingHistory.take(4).map((h) => ListTile(
                        leading: const Icon(Icons.history, color: Colors.white54),
                        title: Text(h),
                        onTap: () => _searchSongs(h),
                        trailing: IconButton(
                          icon: const Icon(Icons.north_west, size: 18, color: Colors.white54),
                          onPressed: () {
                            _searchCtrl.text = h;
                            _onSearchChanged(h);
                          },
                        ),
                      )),
                  ..._suggestions
                      .where((s) => !matchingHistory.contains(s))
                      .map((sug) => ListTile(
                            leading: const Icon(Icons.search, color: Colors.white54),
                            title: Text(sug),
                            onTap: () => _searchSongs(sug),
                            trailing: IconButton(
                              icon: const Icon(Icons.north_west, size: 18, color: Colors.white54),
                              onPressed: () {
                                _searchCtrl.text = sug;
                                _onSearchChanged(sug);
                              },
                            ),
                          )),
                ],
              ),
            )
          else
            const Expanded(
              child: Center(
                child: Text('Şarkı, sanatçı veya söz aratın', style: TextStyle(color: Colors.white54)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLibraryTab() {
    return SafeArea(
      child: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Kitaplık', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
                  Row(
                    children: [
                      if (_isImportingPlaylist)
                        const Padding(
                          padding: EdgeInsets.only(right: 10),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          ),
                        )
                      else
                        TextButton.icon(
                          onPressed: _showImportPlaylistDialog,
                          icon: const Icon(Icons.link, size: 18, color: Colors.white),
                          label: const Text('YT Aktar', style: TextStyle(color: Colors.white)),
                        ),
                    ],
                  ),
                ],
              ),
              if (_downloadingIds.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: const [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.greenAccent),
                      ),
                      SizedBox(width: 8),
                      Text('Şarkılar indiriliyor...', style: TextStyle(color: Colors.greenAccent, fontSize: 12)),
                    ],
                  ),
                ),
              const SizedBox(height: 18),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    gradient: const LinearGradient(colors: [Color(0xFF00B09B), Color(0xFF96C93D)]),
                  ),
                  child: const Icon(Icons.download_done, color: Colors.white),
                ),
                title: const Text('İndirilenler', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('İnternetsiz çal • ${_downloadedSongs.length} parça',
                    style: const TextStyle(color: Colors.white60)),
                onTap: () => _openPlaylistDetail('İndirilenler', _downloadedSongs, isDownloads: true),
                trailing: IconButton(
                  icon: const Icon(Icons.sync, color: Colors.white70),
                  tooltip: 'Wi-Fi ile indir',
                  onPressed: () {
                    _syncWifiDownloads();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Wi-Fi bağlantısı kontrol ediliyor...')),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    gradient: const LinearGradient(colors: [Color(0xFF7B61FF), Color(0xFFE07BFF)]),
                  ),
                  child: const Icon(Icons.thumb_up, color: Colors.white),
                ),
                title: const Text('Beğendiğim müzikler', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('Otomatik oynatma listesi • ${_likedSongs.length} parça',
                    style: const TextStyle(color: Colors.white60)),
                onTap: () => _openPlaylistDetail('Beğendiğim müzikler', _likedSongs),
              ),
              const SizedBox(height: 8),
              ..._playlists.asMap().entries.map((entry) {
                final idx = entry.key;
                final pl = entry.value;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: const Color(0xFF212121),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: pl.songs.isNotEmpty
                        ? _songThumb(pl.songs.first.thumb, size: 54)
                        : const Icon(Icons.queue_music, color: Colors.white54),
                  ),
                  title: Text(pl.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('Oynatma listesi • ${pl.songs.length} parça',
                      style: const TextStyle(color: Colors.white60)),
                  onTap: () => _openPlaylistDetail(pl.name, pl.songs),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline, color: Colors.white54),
                    onPressed: () => _confirmDeletePlaylist(idx),
                  ),
                );
              }),
              const SizedBox(height: 80),
            ],
          ),
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.extended(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
              onPressed: () => _showCreatePlaylistDialog(),
              icon: const Icon(Icons.add),
              label: const Text('Yeni', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniPlayer() {
    final song = _currentSong;
    if (song == null) return const SizedBox.shrink();

    return GestureDetector(
      onTap: _openFullPlayer,
      child: Container(
        height: 64,
        color: const Color(0xFF212121),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            _songThumb(song.thumb, size: 46),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                    _isPlayingOffline ? '${song.artist} • Çevrimdışı' : song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            if (_isLoadingAudio)
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            else
              IconButton(
                icon: Icon(_isPlaying ? Icons.pause : Icons.play_arrow, size: 30),
                onPressed: () => _isPlaying ? _pause() : _resume(),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_buildHomeTab(), _buildSearchTab(), _buildLibraryTab()];
    return Scaffold(
      body: pages[_tabIndex],
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildMiniPlayer(),
          BottomNavigationBar(
            backgroundColor: const Color(0xFF181818),
            selectedItemColor: Colors.white,
            unselectedItemColor: Colors.white54,
            currentIndex: _tabIndex,
            onTap: (i) => setState(() => _tabIndex = i),
            items: const [
              BottomNavigationBarItem(icon: Icon(Icons.home_filled), label: 'Ana Sayfa'),
              BottomNavigationBarItem(icon: Icon(Icons.search), label: 'Ara'),
              BottomNavigationBarItem(icon: Icon(Icons.library_music), label: 'Kitaplık'),
            ],
          ),
        ],
      ),
    );
  }
}
