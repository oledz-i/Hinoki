# Vita3KiOS: creates the iOS app target. Included from vita3k/CMakeLists.txt when IOS is set,
# in place of the desktop executable and the Android shared library.

enable_language(Swift)

set(VITA3K_IOS_SWIFT_SOURCES
	ios/ui/Compat.swift
	ios/ui/SaveStates.swift
	ios/ui/AutoCheckpoint.swift
	ios/ui/LibraryHost.swift
	ios/ui/JITEnabler.swift
	ios/ui/JITDoctor.swift
	ios/ui/InstantReplay.swift
	ios/ui/ScreenTranslator.swift
	ios/ui/HinokiBrand.swift
	ios/ui/LibraryModel.swift
	ios/ui/LibraryView.swift
	ios/ui/SettingsView.swift
	ios/ui/SetupCheckView.swift
	ios/ui/VitaButtonMapView.swift
	ios/ui/PluginsView.swift
	ios/ui/HinokiFilePicker.swift
	ios/ui/N3DSGameView.swift
	ios/ui/N3DSLaunchScreen.swift
	ios/ui/N3DSSettingsView.swift
	ios/ui/TouchControls.swift
	ios/ui/StickShape.swift
	ios/ui/TouchExtras.swift
	ios/ui/Localization.swift
	ios/ui/CloudSaves.swift
	ios/ui/CloudSync.swift
	ios/ui/SaveTransfer.swift
	ios/ui/N3DSArt.swift
	ios/ui/N3DSGameExtras.swift
	ios/ui/N3DSOnline.swift
	ios/ui/N3DSTV.swift
	ios/ui/DualSenseExtras.swift
	ios/ui/CloudSettings.swift
	ios/ui/ModCatalog.swift
	ios/ui/SwitchContent.swift
	ios/ui/SwitchMods.swift
	ios/ui/SwitchPage.swift
	ios/ui/SwitchTools.swift
	ios/ui/FirmwareDownload.swift
	ios/ui/CommunityCompat.swift
	ios/ui/WhatsNew.swift
	ios/ui/GameCompression.swift
	ios/ui/Updater.swift
	ios/ui/TrophiesView.swift
	ios/ui/SetupGuide.swift
	ios/ui/GitHubReport.swift
	ios/ui/GameIntents.swift
	ios/ui/VitaQuickMenu.swift
	ios/ui/TrophyBanner.swift
	ios/ui/MenuMusic.swift
	ios/ui/GameSettingsView.swift
	ios/ui/PerformanceHUD.swift
	ios/ui/SessionRecap.swift
	ios/ui/CrashGuard.swift
	ios/ui/AnimatedBackground.swift
	ios/ui/VitaHomeView.swift
	ios/ui/VitaHomeScreen.swift
	ios/ui/VitaCustomThemes.swift
	ios/ui/RecompStore.swift
)

add_executable(vita3k MACOSX_BUNDLE
	ios/main_ios.cpp
	ios/ios_platform.mm
	ios/ios_platform.h
	ios/ios_session.cpp
	ios/crash_report.cpp
	ios/crash_report.h
	ios/cheats.cpp
	ios/cheats.h
	ios/game_extras.cpp
	ios/game_extras.h
	ios/ios_session.h
	ios/controls/virtual_pad.cpp
	ios/controls/virtual_pad.h
	ios/jit/ios_jit.cpp
	ios/jit/ios_jit.h
	ios/ramhelper/ram_helpers.mm
	ios/ramhelper/builtin_jit.mm
	ios/ramhelper/builtin_jit.h
	ios/ramhelper/log.cpp
	ios/ramhelper/ram_helpers.h
	ios/ramhelper/protocol.h
	ios/bridge/vita3k_bridge.cpp
	ios/bridge/vita3k_bridge.h
	ios/n3ds/n3ds.cpp
	ios/n3ds/n3ds.h
	ios/n3ds/ctr_crypto.cpp
	ios/n3ds/ctr_crypto.h
	ios/patcher/xdelta_patch.cpp
	ios/patcher/xdelta_patch.h
	ios/patcher/rom_patch.cpp
	ios/patcher/rom_patch.h
	ios/patcher/archive_7z.cpp
	ios/patcher/archive_7z.h
	${VITA3K_IOS_SWIFT_SOURCES}
	interface.cpp
	performance.cpp
)

target_include_directories(vita3k PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(vita3k PRIVATE
	net
	savestate
	hinoki_xdelta
	hinoki_7z
	SDL3::SDL3
	pugixml::pugixml
	moltenvk_static
	codec
	crypto
	"-framework Foundation"
	"-framework UIKit"
	"-framework SwiftUI"
	"-framework UniformTypeIdentifiers"
	"-framework GameController"
	"-framework AVFoundation"
	"-framework CoreMotion"
	"-framework Photos"
	"-framework Security"
	"-framework ReplayKit"
	"-framework Vision"
	"-framework VideoToolbox"
	"-framework CoreSpotlight"
	"-framework WebKit"
	# iOS 18 and later only (Translate screen); weak so iOS 16 and 17 still launch
	"-weak_framework Translation"
)

# Objective-C++ sources use ARC
set_source_files_properties(ios/ios_platform.mm ios/ramhelper/ram_helpers.mm ios/ramhelper/builtin_jit.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")

set_target_properties(vita3k PROPERTIES
	Swift_LANGUAGE_VERSION 5
	XCODE_ATTRIBUTE_SWIFT_VERSION "5.0"
	XCODE_ATTRIBUTE_SWIFT_OBJC_BRIDGING_HEADER "${CMAKE_CURRENT_SOURCE_DIR}/ios/ui/Vita3K-Bridging-Header.h"
	XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET "15.0"
)

