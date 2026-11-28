# Crow: package the plain app only (upstream also built a +SideStore variant, not needed here)
mv "$archive_path.xcarchive/Products/Applications" Payload

# SideStoreSupport.framework is only used by the +SideStore variant
rm -rf Payload/LiveContainer.app/Frameworks/SideStoreSupport.framework

# bundled offline fallback for the Crow manifest (repo-root apps.json is the only copy)
cp apps.json Payload/LiveContainer.app/apps.json

# SideStore compares the source's version with the installed app's CFBundleShortVersionString, so stamp a per-build version
base=$(plutil -extract CFBundleShortVersionString raw Payload/LiveContainer.app/Info.plist)
echo "$base.${GITHUB_RUN_NUMBER:-0}" > version.txt
plutil -replace CFBundleShortVersionString -string "$(cat version.txt)" Payload/LiveContainer.app/Info.plist

zip -r "Crow.ipa" "Payload" -x "._*" -x ".DS_Store" -x "__MACOSX"
