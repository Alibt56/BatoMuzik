import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.ali.ytm_player.channel.audio',
    androidNotificationChannelName: 'BatoMuzik Oynatma',
    androidNotificationOngoing: true,
  );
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

class _ResolvedStream {
  final Uri url;
  final Map<String, String>? headers;
  _ResolvedStream(this.url, [this.headers]);
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final YoutubeExplode _yt = YoutubeExplode();
  final AudioPlayer _player = AudioPlayer();
  final SpeechToText _speech = SpeechToText();
  final TextEditingController _searchCtrl = TextEditingController();
  final Random _rng = Random();

  int _tabIndex = 0;
  bool _isSearching = false;
  bool _isListening = false;
  bool _isLoadingAudio = false;
  bool _isShuffle = false;
  bool _isRepeatOne = false;

  List<Song> _searchResults = [];
  List<String> _searchHistory = [];
  List<Song> _recentSongs = [];
  List<Song> _likedSongs = [];
  List<UserPlaylist> _playlists = [];

  List<Song> _queue = [];
  int _queueIndex = -1;
  Song? get _currentSong =>
      (_queueIndex >= 0 && _queueIndex < _queue.length) ? _queue[_queueIndex] : null;

  final List<String> _moods = ['Uyku', 'Hüzünlü', 'Enerjik', 'Keyifli', 'Rahatlama'];

  @override
  void initState() {
    super.initState();
    _loadData();
    _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        if (_isRepeatOne) {
          _player.seek(Duration.zero);
          _player.play();
        } else {
          _playNext();
        }
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _player.dispose();
    _yt.close();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _searchHistory = prefs.getStringList('searchHistory') ?? [];
      final recentRaw = prefs.getString('recentSongs');
      if (recentRaw != null) {
        _recentSongs = (jsonDecode(recentRaw) as List).map((e) => Song.fromJson(e)).toList();
      }
      final likedRaw = prefs.getString('likedSongs');
      if (likedRaw != null) {
        _likedSongs = (jsonDecode(likedRaw) as List).map((e) => Song.fromJson(e)).toList();
      }
      final plRaw = prefs.getString('playlists');
      if (plRaw != null) {
        _playlists = (jsonDecode(plRaw) as List).map((e) => UserPlaylist.fromJson(e)).toList();
      }
    });
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('searchHistory', _searchHistory);
    await prefs.setString('recentSongs', jsonEncode(_recentSongs.map((e) => e.toJson()).toList()));
    await prefs.setString('likedSongs', jsonEncode(_likedSongs.map((e) => e.toJson()).toList()));
    await prefs.setString('playlists', jsonEncode(_playlists.map((e) => e.toJson()).toList()));
  }

  Future<void> _searchSongs(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;

    setState(() {
      _isSearching = true;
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
          const SnackBar(content: Text('Arama sırasında bir hata oluştu.')),
        );
      }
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

  Future<_ResolvedStream?> _fetchInnertube(
    String videoId,
    Map<String, dynamic> clientContext,
    String userAgent,
  ) async {
    final res = await http
        .post(
          Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': userAgent,
          },
          body: jsonEncode({
            'videoId': videoId,
            'context': {'client': clientContext},
            'contentCheckOk': true,
            'racyCheckOk': true,
          }),
        )
        .timeout(const Duration(seconds: 7));

    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    final streaming = data['streamingData'];
    if (streaming == null) return null;

    final adaptive = (streaming['adaptiveFormats'] as List?) ?? [];
    final formats = (streaming['formats'] as List?) ?? [];

    // Once MP4/M4A ses akisi ara
    final mp4Audios = adaptive.where((f) {
      final mime = (f['mimeType'] ?? '').toString();
      final url = f['url']?.toString() ?? '';
      return mime.startsWith('audio/mp4') && url.isNotEmpty;
    }).toList();

    if (mp4Audios.isNotEmpty) {
      mp4Audios.sort((a, b) => ((b['bitrate'] ?? 0) as int).compareTo((a['bitrate'] ?? 0) as int));
      return _ResolvedStream(
        Uri.parse(mp4Audios.first['url'].toString()),
        {'User-Agent': userAgent},
      );
    }

    // Herhangi bir dogrudan ses akisi
    final anyAudios = adaptive.where((f) {
      final mime = (f['mimeType'] ?? '').toString();
      final url = f['url']?.toString() ?? '';
      return mime.startsWith('audio/') && url.isNotEmpty;
    }).toList();

    if (anyAudios.isNotEmpty) {
      anyAudios.sort((a, b) => ((b['bitrate'] ?? 0) as int).compareTo((a['bitrate'] ?? 0) as int));
      return _ResolvedStream(
        Uri.parse(anyAudios.first['url'].toString()),
        {'User-Agent': userAgent},
      );
    }

    // Yedek: muxed akis
    for (final f in formats) {
      final url = f['url']?.toString() ?? '';
      if (url.isNotEmpty) {
        return _ResolvedStream(Uri.parse(url), {'User-Agent': userAgent});
      }
    }

    return null;
  }

  Future<_ResolvedStream> _resolvePlayableUrl(String videoId) async {
    final errors = <String>[];

    // 1. Yontem: Dogrudan YouTube Innertube API (Guncel istemciler)
    final innertubeClients = [
      {
        'name': 'ANDROID_VR',
        'ua': 'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
        'ctx': {
          'clientName': 'ANDROID_VR',
          'clientVersion': '1.60.19',
          'deviceMake': 'Oculus',
          'deviceModel': 'Quest 3',
          'androidSdkVersion': 32,
          'osName': 'Android',
          'osVersion': '12L',
          'hl': 'tr',
          'gl': 'TR',
        },
      },
      {
        'name': 'IOS',
        'ua': 'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
        'ctx': {
          'clientName': 'IOS',
          'clientVersion': '20.10.4',
          'deviceMake': 'Apple',
          'deviceModel': 'iPhone16,2',
          'osName': 'iPhone',
          'osVersion': '18.3.2.22D82',
          'hl': 'tr',
          'gl': 'TR',
        },
      },
      {
        'name': 'ANDROID_MUSIC',
        'ua': 'com.google.android.apps.youtube.music/7.27.52 (Linux; U; Android 14) gzip',
        'ctx': {
          'clientName': 'ANDROID_MUSIC',
          'clientVersion': '7.27.52',
          'androidSdkVersion': 34,
          'osName': 'Android',
          'osVersion': '14',
          'hl': 'tr',
          'gl': 'TR',
        },
      },
    ];

    for (final c in innertubeClients) {
      try {
        final stream = await _fetchInnertube(
          videoId,
          c['ctx'] as Map<String, dynamic>,
          c['ua'] as String,
        );
        if (stream != null) return stream;
        errors.add('${c['name']}: akış yok');
      } catch (e) {
        errors.add('${c['name']}: $e');
      }
    }

    // 2. Yontem: youtube_explode_dart yedek
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(videoId)
          .timeout(const Duration(seconds: 6));
      if (manifest.audioOnly.isNotEmpty) {
        return _ResolvedStream(manifest.audioOnly.withHighestBitrate().url);
      }
      if (manifest.muxed.isNotEmpty) {
        return _ResolvedStream(manifest.muxed.withHighestBitrate().url);
      }
    } catch (e) {
      errors.add('YTExplode: $e');
    }

    throw Exception(errors.join(' | '));
  }

  Future<void> _playQueue(List<Song> songs, int index) async {
    if (index < 0 || index >= songs.length) return;
    setState(() {
      _queue = List.from(songs);
      _queueIndex = index;
      _isLoadingAudio = true;
    });

    final song = _queue[_queueIndex];
    _recentSongs.removeWhere((s) => s.id == song.id);
    _recentSongs.insert(0, song);
    if (_recentSongs.length > 20) _recentSongs = _recentSongs.sublist(0, 20);
    _saveData();

    try {
      final resolved = await _resolvePlayableUrl(song.id);

      final source = AudioSource.uri(
        resolved.url,
        headers: resolved.headers,
        tag: MediaItem(
          id: song.id,
          title: song.title,
          artist: song.artist,
          artUri: Uri.parse(song.thumb),
        ),
      );
      await _player.setAudioSource(source);
      await _player.play();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Hata: $e'),
            duration: const Duration(seconds: 6),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoadingAudio = false);
    }
  }

  void _playNext() {
    if (_queue.isEmpty) return;
    if (_isShuffle && _queue.length > 1) {
      int nextIdx = _rng.nextInt(_queue.length);
      if (nextIdx == _queueIndex) nextIdx = (nextIdx + 1) % _queue.length;
      _playQueue(_queue, nextIdx);
    } else if (_queueIndex + 1 < _queue.length) {
      _playQueue(_queue, _queueIndex + 1);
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
    setState(() {
      if (_isLiked(song)) {
        _likedSongs.removeWhere((s) => s.id == song.id);
      } else {
        _likedSongs.insert(0, song);
      }
    });
    _saveData();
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
                Navigator.pop(context);
                if (autoAddSong != null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('"$name" grubuna eklendi')),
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
        builder: (ctx, setSheetState) => SafeArea(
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
                      'Kitaplığa Ekle',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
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

  void _openFullPlayer() {
    if (_currentSong == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF140709),
      builder: (_) => StatefulBuilder(
        builder: (context, setModalState) {
          final song = _currentSong!;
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
                      const Text('BatoMuzik', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      IconButton(
                        icon: const Icon(Icons.more_vert),
                        onPressed: () => _showAddToPlaylistSheet(song),
                      ),
                    ],
                  ),
                  const Spacer(),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.network(song.thumb, width: 310, height: 310, fit: BoxFit.cover),
                  ),
                  const SizedBox(height: 28),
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
                  const SizedBox(height: 18),
                  SizedBox(
                    height: 42,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        _playerActionPill(
                          icon: Icons.playlist_add,
                          label: 'Ekle',
                          onTap: () => _showAddToPlaylistSheet(song),
                        ),
                        const SizedBox(width: 10),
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
                          icon: Icons.repeat_one,
                          label: 'Tekrarla',
                          active: _isRepeatOne,
                          onTap: () {
                            setState(() => _isRepeatOne = !_isRepeatOne);
                            setModalState(() {});
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  StreamBuilder<Duration>(
                    stream: _player.positionStream,
                    builder: (_, snap) {
                      final pos = snap.data ?? Duration.zero;
                      final dur = _player.duration ?? Duration(seconds: song.durationSec);
                      final maxSec = dur.inSeconds > 0 ? dur.inSeconds.toDouble() : 1.0;
                      return Column(
                        children: [
                          Slider(
                            value: pos.inSeconds.clamp(0, maxSec.toInt()).toDouble(),
                            max: maxSec,
                            activeColor: Colors.white,
                            inactiveColor: Colors.white24,
                            onChanged: (v) => _player.seek(Duration(seconds: v.toInt())),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(_fmt(pos), style: const TextStyle(fontSize: 12, color: Colors.white70)),
                              Text(_fmt(dur), style: const TextStyle(fontSize: 12, color: Colors.white70)),
                            ],
                          ),
                        ],
                      );
                    },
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
                      StreamBuilder<PlayerState>(
                        stream: _player.playerStateStream,
                        builder: (_, snap) {
                          final playing = snap.data?.playing ?? false;
                          return CircleAvatar(
                            radius: 34,
                            backgroundColor: Colors.white,
                            child: IconButton(
                              icon: Icon(
                                playing ? Icons.pause : Icons.play_arrow,
                                color: Colors.black,
                                size: 36,
                              ),
                              onPressed: () => playing ? _player.pause() : _player.play(),
                            ),
                          );
                        },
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
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _openPlaylistDetail(String title, List<Song> songs, {bool canRemove = true}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StatefulBuilder(
          builder: (ctx, setInner) => Scaffold(
            appBar: AppBar(title: Text(title)),
            body: songs.isEmpty
                ? const Center(
                    child: Text(
                      'Bu listede henüz şarkı yok.\nAra sekmesinden şarkı ekleyebilirsin.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    itemCount: songs.length,
                    itemBuilder: (_, i) {
                      final s = songs[i];
                      return ListTile(
                        leading: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.network(s.thumb, width: 52, height: 52, fit: BoxFit.cover),
                        ),
                        title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () => _playQueue(songs, i),
                        trailing: canRemove
                            ? IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.white54),
                                onPressed: () {
                                  setState(() => songs.removeAt(i));
                                  setInner(() {});
                                  _saveData();
                                },
                              )
                            : null,
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildHomeTab() {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: const [
              CircleAvatar(
                radius: 14,
                backgroundColor: Color(0xFFFF0033),
                child: Icon(Icons.play_arrow, color: Colors.white, size: 18),
              ),
              SizedBox(width: 10),
              Text('BatoMuzik', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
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
          const SizedBox(height: 24),
          if (_recentSongs.isEmpty && _playlists.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 80),
              child: Column(
                children: [
                  const Icon(Icons.music_note_rounded, size: 64, color: Colors.white24),
                  const SizedBox(height: 16),
                  const Text(
                    'Henüz dinlediğin bir şarkı yok',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'İstediğin şarkıyı bulmak için Ara sekmesine geç.',
                    style: TextStyle(color: Colors.white54),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: () => setState(() => _tabIndex = 1),
                    icon: const Icon(Icons.search),
                    label: const Text('Şarkı Ara'),
                  ),
                ],
              ),
            ),
          if (_recentSongs.isNotEmpty) ...[
            const Text('Son Dinlenenler', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _recentSongs.length.clamp(0, 9),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 0.85,
              ),
              itemBuilder: (_, i) {
                final s = _recentSongs[i];
                return GestureDetector(
                  onTap: () => _playQueue(_recentSongs, i),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.network(s.thumb, width: double.infinity, fit: BoxFit.cover),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchTab() {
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
                                  });
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                CircleAvatar(
                  backgroundColor: _isListening ? const Color(0xFFFF0033) : const Color(0xFF1F1F1F),
                  child: IconButton(
                    icon: Icon(_isListening ? Icons.mic : Icons.mic_none, color: Colors.white),
                    onPressed: _toggleVoiceSearch,
                  ),
                ),
              ],
            ),
          ),
          if (_isSearching)
            const Expanded(child: Center(child: CircularProgressIndicator(color: Colors.white)))
          else if (_searchResults.isEmpty)
            Expanded(
              child: _searchHistory.isEmpty
                  ? const Center(
                      child: Text('Şarkı, sanatçı veya söz aratın', style: TextStyle(color: Colors.white54)),
                    )
                  : ListView.builder(
                      itemCount: _searchHistory.length,
                      itemBuilder: (_, i) {
                        final h = _searchHistory[i];
                        return ListTile(
                          leading: const Icon(Icons.history, color: Colors.white54),
                          title: Text(h),
                          onTap: () => _searchSongs(h),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18, color: Colors.white38),
                            onPressed: () {
                              setState(() => _searchHistory.removeAt(i));
                              _saveData();
                            },
                          ),
                        );
                      },
                    ),
            )
          else
            Expanded(
              child: ListView.builder(
                itemCount: _searchResults.length,
                itemBuilder: (_, i) {
                  final s = _searchResults[i];
                  return ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.network(s.thumb, width: 54, height: 54, fit: BoxFit.cover),
                    ),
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
              const Text('Kitaplık', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
              const SizedBox(height: 20),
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
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.network(pl.songs.first.thumb, fit: BoxFit.cover),
                          )
                        : const Icon(Icons.queue_music, color: Colors.white54),
                  ),
                  title: Text(pl.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('Oynatma listesi • ${pl.songs.length} parça',
                      style: const TextStyle(color: Colors.white60)),
                  onTap: () => _openPlaylistDetail(pl.name, pl.songs),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline, color: Colors.white54),
                    onPressed: () {
                      setState(() => _playlists.removeAt(idx));
                      _saveData();
                    },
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
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.network(song.thumb, width: 46, height: 46, fit: BoxFit.cover),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: Colors.white70)),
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
              StreamBuilder<PlayerState>(
                stream: _player.playerStateStream,
                builder: (_, snap) {
                  final playing = snap.data?.playing ?? false;
                  return IconButton(
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow, size: 30),
                    onPressed: () => playing ? _player.pause() : _player.play(),
                  );
                },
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
