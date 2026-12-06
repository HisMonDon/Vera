import 'dart:async';
import 'dart:math';

import 'package:vera/globals.dart' as global;
import 'package:vera/views/pages/videos/not_logged_in.dart';
import 'package:vera/widgets/timed_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:widget_mask/widget_mask.dart';
import 'package:auto_size_text/auto_size_text.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vera/globals.dart' as globals;
import 'package:vera/views/pages/videos/physics_videos/topic_registry.dart';
import 'package:vera/views/pages/videos/physics_videos/video_catalog.dart';
import 'package:vera/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
//import 'package:video_thumbnail/video_thumbnail.dart'; perchance use this for later purposes if current extractvideoimage still doesnt support ios or android in future?
import 'package:media_kit/media_kit.dart';
import 'dart:ui' as ui;
import 'package:beamer/beamer.dart';
//import 'package:media_kit_video/media_kit_video.dart';
//import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:vera/widgets/pet.dart';
import 'package:vera/main.dart';

const _petQuirkAnimations = [
  VeraAnimation.waving,
  VeraAnimation.jumping,
];

class HomePage extends StatefulWidget {
  HomePage({super.key});
  @override
  State createState() => _HomePageState();
  final String videoUrl =
      globals.videoOfTheDay[globals.videoOfTheDayIndex]['videoLink'] ?? '';
}

class _HomePageState extends State {
  VeraAnimation veraAnimation = VeraAnimation.idle;
  Timer? _petQuirkTimer;
  final _authService = AuthService();
  final TextEditingController _nameController = TextEditingController();
  String _displayName = ''; // stores name without comma prefix
  bool _isLoading = true; // handles initial loading state
  final player = Player();
  final String featuredTitle =
      globals.videoOfTheDay[globals.videoOfTheDayIndex]['videoTitle'] ?? '';
  final Color thumbnailColor =
      globals.videoOfTheDay[globals.videoOfTheDayIndex]['thumbnailColor']!;
  // Resolved from the topic key so the featured card names the unit the same
  // way Explore and the player do.
  final String featuredUnit = TopicRegistry.nameOf(
    globals.videoOfTheDay[globals.videoOfTheDayIndex]['topicKey'] ?? '',
  );
  @override
  void initState() {
    super.initState();
    _initData();
    _scheduleNextPetQuirk();
  }

//.
  void _scheduleNextPetQuirk() {
    final wait = Duration(seconds: 4 + Random().nextInt(5));
    _petQuirkTimer = Timer(wait, () {
      if (!mounted) return;
      if (veraAnimation != VeraAnimation.idle) {
        _scheduleNextPetQuirk();
        return;
      }
      setState(() {
        veraAnimation =
            _petQuirkAnimations[Random().nextInt(_petQuirkAnimations.length)];
      });
      _petQuirkTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        setState(() {
          veraAnimation = VeraAnimation.idle;
        });
        _scheduleNextPetQuirk();
      });
    });
  }

  @override
  void dispose() {
    _petQuirkTimer?.cancel();
    super.dispose();
  }

  Future _initData() async {
    await _loadAuthData();
    await _loadUserName();
    await _loadPastVideos();
    setState(() => _isLoading = false);
  }
  //**_________________________________________ */

  Future _loadAuthData() async {
    // Refresh first: if the session has ended, this clears the stored userId,
    // and reading it beforehand would put the old account back in memory.
    final idToken = await _authService.validIdToken();
    final prefs = await SharedPreferences.getInstance();
    final userId = prefs.getString('userId') ?? '';
    if (!mounted) return;
    setState(() {
      globals.userId = userId;
      globals.idToken = idToken;
    });
  }

  Future _loadPastVideos() async {
    try {
      if (globals.isLoggedIn &&
          globals.userId.isNotEmpty &&
          globals.idToken.isNotEmpty) {
        final firestoreVideos = await fetchPastVideosFromFirestore(
          globals.userId,
          globals.idToken,
        );

        // Null means the read failed: keep the cached copy rather than
        // replacing it with an empty list.
        if (firestoreVideos != null) {
          final videos = mergePastVideos(null, firestoreVideos);
          await savePastVideosLocally(videos);
          if (!mounted) return;
          setState(() {
            globals.pastVideos = videos;
          });
          return;
        }
      }
      final localVideos = await getPastVideosLocally();
      if (!mounted) return;
      setState(() {
        globals.pastVideos = localVideos;
      });
    } catch (e) {
      print("Error loading past videos?! Error: $e");
      final localVideos = await getPastVideosLocally();
      if (!mounted) return;
      setState(() {
        globals.pastVideos = localVideos;
      });
    }
  }
  //

  Future _loadUserName() async {
    try {
      final savedName = await _authService.getSavedUserName() ?? '';

      if (savedName.isNotEmpty) {
        globals.userName = savedName;
        setState(() {
          _displayName = savedName;
        });
        return;
      }

      final uid = globals.userId;
      final idToken = globals.idToken;
      if (uid.isNotEmpty && idToken.isNotEmpty) {
        final name = await _authService.getUserNameFromFirestore(uid, idToken);
        if (name != null) {
          globals.userName = name;
          setState(() {
            _displayName = name;
          });
          await _authService.saveUserName(name);
        }
      }
    } catch (e) {
      print("error loading username: $e");
    }
  }

  Future openDialog() => showDialog(
        context: context,
        builder: (dialogContext) {
          _nameController.text = _displayName; // show raw name without comma
          return AlertDialog(
            title: Text(
              'Edit Name',
              style: TextStyle(
                color: globals.isLight
                    ? Color.fromARGB(255, 7, 77, 53)
                    : Colors.white,
              ),
            ),
            content: TextFormField(
              style: TextStyle(
                color: globals.isLight
                    ? Color.fromARGB(255, 7, 77, 53)
                    : Colors.white,
              ),
              controller: _nameController,
              decoration: InputDecoration(
                labelText: 'Enter new name',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.person),
                iconColor: globals.isLight
                    ? Color.fromARGB(255, 7, 77, 53)
                    : Colors.white,
              ),
            ),
            actions: [
              TextButton(
                child: Text('CANCEL'),
                onPressed: () async {
                  Navigator.of(dialogContext).pop();
                },
              ),
              TextButton(
                child: Text('SUBMIT'),
                onPressed: () async {
                  final newName = _nameController.text.trim();
                  setState(() {
                    _displayName = newName; // store raw name
                  });
                  // save raw name without comma
                  await _authService.saveUserName(_displayName);
                  if (newName.isNotEmpty) {
                    final uid = globals.userId;
                    final idToken = await _authService.validIdToken();
                    if (uid.isNotEmpty && idToken.isNotEmpty) {
                      await _authService.saveUserNameToFirestore(
                        uid,
                        _displayName, // save raw name
                        idToken,
                      );
                    }
                  }
                  print("User Name: ${globals.userName}");
                  Navigator.of(dialogContext).pop();
                },
              ),
            ],
          );
        },
      );

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (global.userName == '') {
      global.userName = 'User';
      //global.isLight = false;
    }

    return Scaffold(
      appBar: TimedAppBar(),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 20),
            width: double.infinity,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      'Vera',
                      style: GoogleFonts.mPlus1(
                        fontSize: 48.0,
                        fontWeight: FontWeight.bold,
                        color: globals.isLight
                            ? Color.fromARGB(255, 15, 48, 40)
                            : Colors.white,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: globals.isLight
                            ? Color.fromARGB(255, 15, 48, 40)
                            : Color.fromARGB(255, 167, 198, 131),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Web',
                        style: GoogleFonts.montserrat(
                          fontSize: 16.0,
                          fontWeight: FontWeight.w600,
                          color: globals.isLight
                              ? Colors.white
                              : Color.fromARGB(255, 15, 48, 40),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Column(
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              mainAxisAlignment: MainAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 4,
                                  child: WidgetMask(
                                    blendMode: BlendMode.srcATop,
                                    childSaveLayer: true,
                                    mask: globals.isLight
                                        ? Image(
                                            image: AssetImage(
                                              'images/text_background_light.png',
                                            ),
                                            fit: BoxFit.cover,
                                          )
                                        : Image(
                                            image: AssetImage(
                                              'images/text_background.jpg',
                                            ),
                                            fit: BoxFit.cover,
                                          ),
                                    child: AutoSizeText(
                                      globals.welcomeText,
                                      style: GoogleFonts.inter(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 100,
                                        color: const Color.fromARGB(
                                          255,
                                          255,
                                          255,
                                          255,
                                        ),
                                        decoration: TextDecoration.none,
                                      ),
                                      maxLines: 1,
                                    ),
                                  ),
                                ),
                                Column(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    SizedBox(height: 20),
                                    ElevatedButton(
                                      onPressed: openDialog,
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.transparent,
                                        shadowColor: Colors.transparent,
                                        elevation: 0,
                                        iconSize: 20,
                                      ),
                                      child: Icon(Icons.edit),
                                    ),
                                    SizedBox(height: 10),
                                  ],
                                ),
                              ],
                            ),
                            SizedBox(height: 1),
                            WidgetMask(
                              blendMode: BlendMode.srcATop,
                              childSaveLayer: true,
                              mask: globals.isLight
                                  ? Image(
                                      image: AssetImage(
                                        'images/text_background_light.png',
                                      ),
                                      fit: BoxFit.cover,
                                    )
                                  : Image(
                                      image: AssetImage(
                                        'images/text_background.jpg',
                                      ),
                                      fit: BoxFit.cover,
                                    ),
                              child: AutoSizeText(
                                globals.motivationalMessage,
                                style: GoogleFonts.mPlus1(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 30,
                                  color:
                                      const Color.fromARGB(255, 255, 255, 255),
                                  decoration: TextDecoration.none,
                                ),
                                maxLines: 1,
                              ),
                            ),
                            SizedBox(height: 70),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                //FIRST
                                Column(
                                  children: [
                                    Text(
                                      'Recent Videos Watched',
                                      style: GoogleFonts.mPlus1(
                                        fontSize: ((MediaQuery.of(context)
                                                        .size
                                                        .width) /
                                                    3 +
                                                100) /
                                            30,
                                        color: globals.isLight
                                            ? Color.fromARGB(255, 7, 77, 53)
                                            : Color.fromARGB(
                                                255, 167, 198, 131),
                                      ),
                                    ),
                                    SizedBox(height: 10),
                                    Stack(
                                      children: [
                                        SizedBox(
                                          height: 300,
                                          child: Stack(
                                            alignment: Alignment.centerLeft,
                                            children: [
                                              Container(
                                                width: (MediaQuery.of(
                                                      context,
                                                    ).size.width) -
                                                    ((MediaQuery.of(
                                                              context,
                                                            ).size.width) /
                                                            4 -
                                                        40) -
                                                    100, //replace brackets with whatever explore size is
                                                height: 300,
                                                decoration: BoxDecoration(
                                                  color: Color.fromARGB(
                                                    255,
                                                    15,
                                                    48,
                                                    40,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(15),
                                                ),
                                              ),
                                              Positioned.fill(
                                                child: Align(
                                                  alignment:
                                                      Alignment.topCenter,
                                                  child: Column(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .spaceEvenly,
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .center,
                                                    children: globals.pastVideos
                                                        .asMap()
                                                        .entries
                                                        .map((
                                                      entry,
                                                    ) {
                                                      final index = entry.key;
                                                      final video = entry.value;

                                                      final backgroundColor =
                                                          (index % 2 == 0)
                                                              ? const Color
                                                                  .fromARGB(
                                                                  255,
                                                                  30,
                                                                  60,
                                                                  50,
                                                                )
                                                              : const Color
                                                                  .fromARGB(
                                                                  255,
                                                                  60,
                                                                  90,
                                                                  70,
                                                                ); // color 2

                                                      return Container(
                                                        alignment:
                                                            Alignment.center,
                                                        decoration:
                                                            BoxDecoration(
                                                          color:
                                                              backgroundColor,
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(
                                                            5,
                                                          ),
                                                        ),

                                                        width: (MediaQuery.of(
                                                              context,
                                                            ).size.width) -
                                                            ((MediaQuery.of(
                                                                      context,
                                                                    )
                                                                        .size
                                                                        .width) /
                                                                    4 -
                                                                40) -
                                                            100, //replace brackets with whatever explore size is
                                                        height: 50,
                                                        child: AutoSizeText(
                                                          video,
                                                          style: GoogleFonts
                                                              .montserrat(
                                                            fontSize: 20,
                                                            color: const Color
                                                                .fromARGB(
                                                              255,
                                                              217,
                                                              225,
                                                              207,
                                                            ),
                                                          ),
                                                          maxLines: 1,
                                                        ),
                                                      );
                                                    }).toList(),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (!globals.isLoggedIn)
                                          ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(15),
                                            child: BackdropFilter(
                                              filter: ui.ImageFilter.blur(
                                                sigmaX: 5.0,
                                                sigmaY: 5.0,
                                              ),
                                              child: Container(
                                                width: (MediaQuery.of(
                                                      context,
                                                    ).size.width) -
                                                    ((MediaQuery.of(
                                                              context,
                                                            ).size.width) /
                                                            4 -
                                                        40) -
                                                    100,
                                                height: 300,
                                                color:
                                                    Colors.black.withAlpha(50),
                                              ),
                                            ),
                                          ),
                                        if (!globals.isLoggedIn)
                                          Container(
                                            width: (MediaQuery.of(
                                                  context,
                                                ).size.width) -
                                                ((MediaQuery.of(
                                                          context,
                                                        ).size.width) /
                                                        4 -
                                                    40) -
                                                100, //replace brackets with whatever explore size is,
                                            height: 300,

                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                15,
                                              ),
                                              color: const Color.fromARGB(
                                                200,
                                                60,
                                                90,
                                                70,
                                              ),
                                            ),
                                            child: Center(
                                              child: Column(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  Icon(
                                                    Icons.lock,
                                                    size: 80,
                                                    color: const Color.fromARGB(
                                                      255,
                                                      217,
                                                      225,
                                                      207,
                                                    ),
                                                  ),
                                                  AutoSizeText(
                                                    'Please log in or create a FREE account to access UNLIMITED free videos!',
                                                    style: TextStyle(
                                                      color:
                                                          const Color.fromARGB(
                                                        255,
                                                        217,
                                                        225,
                                                        207,
                                                      ),
                                                      fontSize: 18,
                                                    ),
                                                    maxLines: 2,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                                SizedBox(width: 20),

                                //SECOND
                                //________________________________
                                Column(
                                  children: [
                                    Text(
                                      'Explore',
                                      style: GoogleFonts.mPlus1(
                                        fontSize: ((MediaQuery.of(context)
                                                        .size
                                                        .width) /
                                                    3 +
                                                100) /
                                            30,
                                        color: globals.isLight
                                            ? Color.fromARGB(255, 7, 77, 53)
                                            : Color.fromARGB(
                                                255, 167, 198, 131),
                                      ),
                                    ),
                                    SizedBox(height: 10),
                                    SizedBox(
                                      height: 300,
                                      child: Stack(
                                        alignment: Alignment.centerLeft,
                                        children: [
                                          Container(
                                            width: (MediaQuery.of(
                                                      context,
                                                    ).size.width) /
                                                    4 -
                                                40,
                                            height: 300,
                                            decoration: BoxDecoration(
                                              color: Color.fromARGB(
                                                255,
                                                15,
                                                48,
                                                40,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                15,
                                              ),
                                            ),
                                          ),
                                          Positioned.fill(
                                            child: Align(
                                              alignment: Alignment.topCenter,
                                              child: Column(
                                                mainAxisAlignment:
                                                    MainAxisAlignment
                                                        .spaceEvenly,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.center,
                                                // Driven by topic keys, not
                                                // two index-aligned lists. The
                                                // name and the destination now
                                                // come from the same key, so
                                                // they cannot disagree.
                                                children: TopicRegistry
                                                    .exploreStripKeys
                                                    .asMap()
                                                    .entries
                                                    .map((
                                                  entry,
                                                ) {
                                                  final index = entry.key;
                                                  final topic =
                                                      TopicRegistry.byKey(
                                                          entry.value)!;
                                                  final video = topic.name;

                                                  final backgroundColor =
                                                      (index % 2 != 0)
                                                          ? const Color
                                                              .fromARGB(
                                                              255,
                                                              30,
                                                              60,
                                                              50,
                                                            )
                                                          : const Color
                                                              .fromARGB(
                                                              255,
                                                              60,
                                                              90,
                                                              70,
                                                            ); // color 2

                                                  return Container(
                                                    alignment: Alignment.center,
                                                    decoration: BoxDecoration(
                                                      color: backgroundColor,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              5),
                                                    ),
                                                    width: (MediaQuery.of(
                                                              context,
                                                            ).size.width) /
                                                            2 -
                                                        70,
                                                    height: 50,
                                                    child: ElevatedButton(
                                                      onPressed: () {
                                                        if (!globals
                                                            .isLoggedIn) {
                                                          Navigator.push(
                                                            context,
                                                            MaterialPageRoute(
                                                              builder: (context) =>
                                                                  NotLoggedIn(),
                                                            ),
                                                          );
                                                        } else {
                                                          Navigator.push(
                                                            context,
                                                            MaterialPageRoute(
                                                              builder: (context) =>
                                                                  VideoCatalog
                                                                      .pageFor(topic
                                                                          .key)!(),
                                                            ),
                                                          );
                                                        }
                                                      },
                                                      style: ElevatedButton
                                                          .styleFrom(
                                                        backgroundColor:
                                                            Colors.transparent,
                                                        shadowColor:
                                                            Colors.transparent,
                                                      ),
                                                      child: AutoSizeText(
                                                        video,
                                                        style: GoogleFonts
                                                            .montserrat(
                                                          fontSize: 20,
                                                          color: const Color
                                                              .fromARGB(
                                                            255,
                                                            217,
                                                            225,
                                                            207,
                                                          ),
                                                        ),
                                                        maxLines: 1,
                                                      ),
                                                    ),
                                                  );
                                                }).toList(),
                                              ),
                                            ),
                                          ),
                                          if (!globals.isLoggedIn)
                                            ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                15,
                                              ),
                                              child: BackdropFilter(
                                                filter: ui.ImageFilter.blur(
                                                  sigmaX: 5.0,
                                                  sigmaY: 5.0,
                                                ),
                                                child: Container(
                                                  width: (MediaQuery.of(
                                                            context,
                                                          ).size.width) /
                                                          4 -
                                                      40,
                                                  height: 300,
                                                  color: Colors.black
                                                      .withAlpha(50),
                                                ),
                                              ),
                                            ),
                                          if (!globals.isLoggedIn)
                                            MouseRegion(
                                              cursor: SystemMouseCursors.click,
                                              child: GestureDetector(
                                                onTap: () {
                                                  Beamer.of(context)
                                                      .beamToNamed('/profile');
                                                },
                                                child: Container(
                                                  width: (MediaQuery.of(
                                                            context,
                                                          ).size.width) /
                                                          4 -
                                                      40,
                                                  height: 300,
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            15),
                                                    color: const Color.fromARGB(
                                                      200,
                                                      60,
                                                      90,
                                                      70,
                                                    ),
                                                  ),
                                                  child: Center(
                                                    child: Column(
                                                      mainAxisAlignment:
                                                          MainAxisAlignment
                                                              .center,
                                                      children: [
                                                        Icon(
                                                          Icons.lock,
                                                          size:
                                                              60, // Smaller size due to narrower container
                                                          color: const Color
                                                              .fromARGB(
                                                            255,
                                                            217,
                                                            225,
                                                            207,
                                                          ),
                                                        ),
                                                        Padding(
                                                          padding: EdgeInsets
                                                              .symmetric(
                                                            horizontal: 8.0,
                                                          ),
                                                          child: AutoSizeText(
                                                            'CLICK HERE TO LOG IN OR REGISTER',
                                                            style: TextStyle(
                                                              color: const Color
                                                                  .fromARGB(
                                                                255,
                                                                217,
                                                                225,
                                                                207,
                                                              ),
                                                              fontSize: 16,
                                                            ),
                                                            maxLines: 2,
                                                            textAlign: TextAlign
                                                                .center,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: MyApp.petEnabledNotifier,
                          builder: (context, petEnabled, _) {
                            if (!petEnabled) return const SizedBox.shrink();
                            return Positioned(
                              top: -10,
                              right: 120,
                              child: MouseRegion(
                                onEnter: (_) => setState(() {
                                  veraAnimation = VeraAnimation.waving;
                                }),
                                onExit: (_) => setState(() {
                                  veraAnimation = VeraAnimation.idle;
                                }),
                                child: VeraPet(
                                  animation: veraAnimation,
                                  width: 220,
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    SizedBox(height: 20),
                    //====================================================================//
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          'Featured Video of the Day',
                          style: GoogleFonts.mPlus1(
                            fontSize: ((MediaQuery.of(context).size.width) / 3 +
                                    100) /
                                30,
                            color: globals.isLight
                                ? Color.fromARGB(255, 7, 77, 53)
                                : Color.fromARGB(255, 167, 198, 131),
                          ),
                        ),
                        SizedBox(height: 10),
                        SizedBox(
                          height: 600,
                          child: Stack(
                            alignment: Alignment.topCenter,
                            children: [
                              Container(
                                width: (MediaQuery.of(context).size.width) - 80,
                                height: 600,
                                decoration: BoxDecoration(
                                  color: Color.fromARGB(255, 15, 48, 40),
                                  borderRadius: BorderRadius.circular(15),
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                mainAxisAlignment: MainAxisAlignment.start,
                                children: [
                                  SizedBox(height: 20),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.transparent,
                                      shadowColor: Colors.transparent,
                                      foregroundColor: Colors.transparent,
                                      shape: RoundedRectangleBorder(),
                                    ),
                                    onPressed: () {
                                      final curriculumKey =
                                          globals.videoOfTheDay[
                                                  globals.videoOfTheDayIndex]
                                              ['curriculumKey'] as String;
                                      context.beamToNamed(
                                        '/videos/watch/video_of_the_day/$curriculumKey',
                                      );
                                    },
                                    child: Stack(
                                      alignment: Alignment.topCenter,
                                      children: [
                                        Container(
                                          height: 560,
                                          width: (MediaQuery.of(
                                                context,
                                              ).size.width) -
                                              120,
                                          alignment: Alignment.topCenter,
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              15,
                                            ),
                                            color: thumbnailColor,
                                          ),
                                          child: SizedBox(
                                            height: 560,
                                            width: (MediaQuery.of(
                                                  context,
                                                ).size.width) -
                                                120,
                                            child: Image(
                                              fit: BoxFit.cover,
                                              image: AssetImage(
                                                'images/featured_video_background.png',
                                              ),
                                            ),
                                          ),
                                        ),
                                        Column(
                                          children: [
                                            SizedBox(height: 60),
                                            Container(
                                              width: (MediaQuery.of(
                                                    context,
                                                  ).size.width) -
                                                  120,
                                              height: 80,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.rectangle,
                                                color: Color.fromARGB(
                                                  255,
                                                  15,
                                                  48,
                                                  40,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 60,
                                          ),
                                          child: Align(
                                            alignment: Alignment.topCenter,
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              mainAxisSize: MainAxisSize.max,
                                              children: [
                                                SizedBox(
                                                  width: MediaQuery.of(
                                                        context,
                                                      ).size.width -
                                                      130,
                                                  height: 80,
                                                  child: AutoSizeText(
                                                    "$featuredUnit: $featuredTitle",
                                                    style:
                                                        GoogleFonts.bebasNeue(
                                                      fontSize: 60,
                                                      color:
                                                          const Color.fromARGB(
                                                        255,
                                                        217,
                                                        225,
                                                        199,
                                                      ),
                                                    ),
                                                    textAlign: TextAlign.center,
                                                    maxFontSize: 80,
                                                    maxLines: 2,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        Positioned.fill(
                                          child: Align(
                                            alignment: Alignment.center,
                                            child: Icon(
                                              Icons.play_circle_fill_rounded,
                                              size: 80,
                                              color: Color.fromARGB(
                                                255,
                                                217,
                                                225,
                                                199,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              if (!globals.isLoggedIn)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(15),
                                  child: BackdropFilter(
                                    filter: ui.ImageFilter.blur(
                                      sigmaX: 5.0,
                                      sigmaY: 5.0,
                                    ),
                                    child: Container(
                                      width:
                                          (MediaQuery.of(context).size.width) -
                                              80,
                                      height: 600,
                                      color: Colors.black.withAlpha(50),
                                    ),
                                  ),
                                ),
                              if (!globals.isLoggedIn)
                                Container(
                                  width:
                                      (MediaQuery.of(context).size.width) - 80,
                                  height: 600,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(15),
                                    color: const Color.fromARGB(
                                      200,
                                      60,
                                      90,
                                      70,
                                    ),
                                  ),
                                  child: Center(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.lock,
                                          size: 80,
                                          color: const Color.fromARGB(
                                            255,
                                            217,
                                            225,
                                            207,
                                          ),
                                        ),
                                        AutoSizeText(
                                          'Please log in or create a FREE account to access UNLIMITED free videos!',
                                          style: TextStyle(
                                            color: const Color.fromARGB(
                                              255,
                                              217,
                                              225,
                                              207,
                                            ),
                                            fontSize: 18,
                                          ),
                                          maxLines: 2,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        //end of featured vid
                      ],
                    ),
                    SizedBox(height: 20),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          "2026 Chenyu Studios",
                          style: TextStyle(
                            fontSize: 10,
                            color: globals.isLight
                                ? Color.fromARGB(255, 0, 0, 0)
                                : Color.fromARGB(255, 255, 255, 255),
                          ),
                        ),
                        SizedBox(width: 3),
                        Icon(
                          Icons.copyright_sharp,
                          size: 15,
                          color: globals.isLight
                              ? Color.fromARGB(255, 0, 0, 0)
                              : Color.fromARGB(255, 255, 255, 255),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
