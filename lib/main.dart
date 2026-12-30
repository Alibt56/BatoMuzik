import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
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
  final SpeechToText _speech = SpeechToText();
  final TextEditingController _searchCtrl = TextEditingController();
  final Random _rng = Random();

  Timer? _suggestDebounce;

  int _tabIndex = 0;
  bool _isSearching = false;
  bool _isListening = false;
  bool _isLoadingAudio = false;
  bool _isLoadingRecs = false;
  bool _isPlaying = false;
  bool _isShuffle = false;
  bool _isRepeatOne = false;
  bool _hasCookies = false;

  int _positionSec = 0;
  int _durationSec = 0;
  StateSetter? _modalSetter;

  List<Song> _searchResults = [];
  List<String> _suggestions = [];
  List<String> _searchHistory = [];
  List<Song> _recentSongs = [];
  List<Song> _recommendedSongs = [];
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
    _checkCookies();
    _playerChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPlayerState' && call.arguments is Map) {
        final args = call.arguments as Map;
        final playing = args['playing'] == true;
        final pos = (args['position'] as num?)?.toInt() ?? 0;
        final dur = (args['duration'] as num?)?.toInt() ?? 0;
        final ended = args['ended'] == true;

        if (mounted) {
          setState(() {
            _isPlaying = playing;
            _positionSec = pos;
            if (dur > 0) _durationSec = dur;
            if (playing) _isLoadingAudio = false;
          });
          _modalSetter?.call(() {});
        }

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

  @override
  void dispose() {
    _suggestDebounce?.cancel();
    _yt.close();
    _searchCtrl.dispose();
    super.dispose();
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
            content: Text(
              ok ? 'YouTube oturumu kaydedildi!' : 'Giriş kaydedilemedi.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Giriş hatası: $e')),
        );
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
      final likedRaw = prefs.getString('likedSongs');
      if (likedRaw != null) {
        _likedSongs = (jsonDecode(likedRaw) as List).map((e) => Song.fromJson(e)).toList();
      }
      final plRaw = prefs.getString('playlists');
      if (plRaw != null) {
        _playlists = (jsonDecode(plRaw) as List).map((e) => UserPlaylist.fromJson(e)).toList();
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
    await prefs.setString('likedSongs', jsonEncode(_likedSongs.map((e) => e.toJson()).toList()));
    await prefs.setString('playlists', jsonEncode(_playlists.map((e) => e.toJson()).toList()));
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
          const SnackBar(content: Text('Arama sırasında bir hata oluştu.')),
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

    // Yedek: sanatci veya sarki adina gore benzerleri getir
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

    setState(() {
      _queue = List.from(songs);
      _queueIndex = index;
      _isLoadingAudio = true;
      _isPlaying = false;
      _positionSec = 0;
      _durationSec = song.durationSec;
    });
    _modalSetter?.call(() {});

    _recentSongs.removeWhere((s) => s.id == song.id);
    _recentSongs.insert(0, song);
    if (_recentSongs.length > 20) _recentSongs = _recentSongs.sublist(0, 20);
    _saveData();
    _refreshRecommendations(song);

    try {
      await _playerChannel.invokeMethod('playVideo', {
        'videoId': song.id,
        'title': song.title,
        'artist': song.artist,
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingAudio = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Hata: $e')),
        );
      }
    }
  }

  Future<void> _pause() async {
    await _playerChannel.invokeMethod('pause');
    if (mounted) setState(() => _isPlaying = false);
    _modalSetter?.call(() {});
  }

  Future<void> _resume() async {
    await _playerChannel.invokeMethod('resume');
    if (mounted) setState(() => _isPlaying = true);
    _modalSetter?.call(() {});
  }

  Future<void> _seekTo(int seconds) async {
    await _playerChannel.invokeMethod('seekTo', {'seconds': seconds});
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

    // Sira bitti: benzer sarkilardan otomatik devam et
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
          _modalSetter = setModalState;
          final song = _currentSong!;
          final maxSec = _durationSec > 0 ? _durationSec.toDouble() : 1.0;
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
                    ],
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
              itemCount: _recentSongs.length.clamp(0, 6),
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
          if (_recommendedSongs.isNotEmpty) ...[
            const SizedBox(height: 26),
            const Text('Senin İçin Önerilenler', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            ..._recommendedSongs.asMap().entries.map((entry) {
              final i = entry.key;
              final s = entry.value;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(s.thumb, width: 52, height: 52, fit: BoxFit.cover),
                ),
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
