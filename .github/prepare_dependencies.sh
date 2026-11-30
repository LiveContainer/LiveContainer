# download openssl
curl -LO https://github.com/krzyzanowskim/OpenSSL/releases/download/3.6.5000/OpenSSL.xcframework.zip
unzip OpenSSL.xcframework.zip
rm OpenSSL.xcframework.zip
mv OpenSSL.xcframework Dependencies/OpenSSL.xcframework

# download StikJIT (MPL-2.0), used by the JITHelper extension
curl -LO https://github.com/StikDebug/StikJIT/releases/download/2.0.1/StikJIT.xcframework.zip
unzip StikJIT.xcframework.zip
rm StikJIT.xcframework.zip
mv StikJIT.xcframework Dependencies/StikJIT.xcframework
