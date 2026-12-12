# Hinoki iOS updates

Preserve the app and RAM helper identities from build 514 (1efe2bf). Keep the bundle IDs, bundle names, display names, executable names and package paths checked by .ci/build-ios.sh. Verify the finished IPA before distributing it. Version and build numbers may advance normally.

Leave Strata and LiveContainer data folder selection to the launcher. Never embed a user's container UUID or change a bundle ID to reconnect storage.
