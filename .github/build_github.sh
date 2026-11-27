# Crow: package the plain app only (upstream also built a +SideStore variant, not needed here)
mv "$archive_path.xcarchive/Products/Applications" Payload

# SideStoreSupport.framework is only used by the +SideStore variant
rm -rf Payload/LiveContainer.app/Frameworks/SideStoreSupport.framework

# bundled offline fallback for the Crow manifest (repo-root apps.json is the only copy)
cp apps.json Payload/LiveContainer.app/apps.json

zip -r "Crow.ipa" "Payload" -x "._*" -x ".DS_Store" -x "__MACOSX"
