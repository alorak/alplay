// swift-tools-version: 6.0
import PackageDescription

/// mpv with every decoder of FFmpeg, built by the media-kit project under the LGPL.
let engineVersion = "v0.7.5"
let engine = [
    "Mpv": "fbffc0b4b1e29e2d7a31142a8229873628df35591fa845ea5d798bbef9760864",
    "Ass": "7e34311392f983c8236f0445753803a0b898121171c4678f604b84376e3ddd16",
    "Avcodec": "78e4a6cc157e50c380698a6fbb51b3936e1d4e363f5966ed35c602a1b2bc6299",
    "Avfilter": "dc3aa1f9cbe19530052e7fd5de7a7d88777c2fac14d17eb5b5c5b8290d2c4f62",
    "Avformat": "abb6af0f017abf2d7d3c9f91e6c9102f6b4296baeed6a758bf7c541f765bc3ba",
    "Avutil": "2a69dc6af741e030cecc03456b86c3227bd6143dafeff037f68fa9360f2106ef",
    "Dav1d": "cfecea0410e450739db36686d2d11142a3cf9b5fee6acc5c377392f8e5a17980",
    "Freetype": "8bfdbcc0b855ba47655d8af7b65aa453b69c7287b8ce0772ac5d5f9b0feb1003",
    "Fribidi": "036efdb3493f7efbfadbe1fe4de0a3066c03b4f948162f68f3a579c62b0729ed",
    "Harfbuzz": "9a0ee76577b5344a9b60349cf99c349b28258f2f42facc107728d1b9d0c876ca",
    "Mbedcrypto": "bdcbc2a23257808e2cb806dee57aaeee159433b7b7c8e9f3c38dcdeb5b9b9ce5",
    "Mbedtls": "1b76cb246827be002167b86cc5e2f62d8f6af42eff66d9b72c24c51bdcecc639",
    "Mbedx509": "da44cf1c890c6dc59d35fe850b2e856b486f92ae5c437f9c4e0f481355b8315b",
    "Png16": "cade28de81f461ba367cf13b0f7bd1ff24e34d844de5f69fc720432f9f3622ae",
    "Swresample": "b3df408cb92ca4f552d2b132c18db01f0995d41bc6e66367b383aba2d0db5aa9",
    "Swscale": "85fa500fb49ba8d1a409863b3ae29d99c6ec513888ac64f2f9ab7fcd9fd50e14",
    "Uchardet": "c2656eb713ff018b3859e8d5ac106ae4b77475d6d3b1a576b9d0db4acf08031d",
    "Xml2": "ce07f10c137ff562a894cc30444ede0c78a12457c618905e78b51abe1ea2b53c",
].sorted { $0.key < $1.key }

let package = Package(
    name: "alplay",
    platforms: [.macOS(.v14)],
    targets: [
        // Swift 6 checks that nothing is shared between threads unsafely.
        .executableTarget(
            name: "alplay",
            dependencies: engine.map { .target(name: $0.key) },
            // OpenGL is deprecated, but it is how mpv draws into the window of another app.
            swiftSettings: [.unsafeFlags(["-Xcc", "-DGL_SILENCE_DEPRECATION"])]),
        // The tests drive the window from closures that Swift 6 would ask to rewrite.
        .testTarget(name: "alplayTests", dependencies: ["alplay"], resources: [.copy("Fixtures")], swiftSettings: [.swiftLanguageMode(.v5)]),
    ] + engine.map { name, checksum in
        .binaryTarget(
            name: name,
            url: "https://github.com/media-kit/libmpv-darwin-build/releases/download/\(engineVersion)/libmpv-xcframeworks_\(engineVersion)_macos-universal-video-full_\(name).zip",
            checksum: checksum)
    }
)
