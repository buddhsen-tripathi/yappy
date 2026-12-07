// Written by tools/model_release.py from exports/yappy-0.1-beta-coreml. Do not edit by hand.
import Foundation

extension ModelRelease {
    static let current = ModelRelease(
        name: "yappy-0.1-beta-coreml",
        baseURL: URL(string: "https://models.heyyappy.com/yappy-0.1-beta-coreml/")!,
        files: [
            .init(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "7e437821efad063b8eaae723efaa5c37572ae5a0c8b14256ffa8f0cd8961d70f"),
            .init(path: "Decoder.mlmodelc/coremldata.bin", bytes: 554, sha256: "2b84067e16a454ec59120765061574d16689df67d70def83639872e75c1f616a"),
            .init(path: "Decoder.mlmodelc/metadata.json", bytes: 3427, sha256: "7e72c46a4a41a57f21e70765a7c514531d3c46f9b1b42583581e039528859091"),
            .init(path: "Decoder.mlmodelc/model.mil", bytes: 13109, sha256: "468479b12b946f46306fb84a3d7f7e07f5d979434a37971c5524f2252e5157c0"),
            .init(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 23604992, sha256: "a171b39f8c37e711aea079c96f973d89953f841053c8d19c74714c111ace94f7"),
            .init(path: "Encoder_v2.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "42a6da389775e5445531001d1f6b70bce926efdaa301eb7ec762f47e2b0e3f5c"),
            .init(path: "Encoder_v2.mlmodelc/coremldata.bin", bytes: 347, sha256: "c41e4b01a8a403de2ddb1382d9d91deba3a2a09919cbf62ba8cc94376d645c9b"),
            .init(path: "Encoder_v2.mlmodelc/metadata.json", bytes: 7740, sha256: "644fcee0e9e4cd784056f8f8e394830c2ed6ac2358fce12f276c06c8787bcc20"),
            .init(path: "Encoder_v2.mlmodelc/model.mil", bytes: 1550871, sha256: "5958b514dd8a16589096c159408c637f5b755e27ee5d5660b18427445c05848b"),
            .init(path: "Encoder_v2.mlmodelc/weights/weight.bin", bytes: 428923530, sha256: "bef461e22f497e92126b6536633e495221ad098c6e39728e86e1455d266e6c7d"),
            .init(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "d8ee85875a373fa4c68c79b52db0580406437ffbfde97f8c9072e8cb53090e83"),
            .init(path: "JointDecisionv3.mlmodelc/coremldata.bin", bytes: 591, sha256: "08c4158029e478751a8a66de6ac039de3def38cb2fa3225f3a46c1a473235d7d"),
            .init(path: "JointDecisionv3.mlmodelc/metadata.json", bytes: 3587, sha256: "157b41e2746fff62542936ed56e67bd7c97db1c814015b6fdcc9802e63236d8f"),
            .init(path: "JointDecisionv3.mlmodelc/model.mil", bytes: 11776, sha256: "d8ffcd13f98edfe63b67f72c2d2fe0cc3702322f2be2b9a5fda19d15d4d666a1"),
            .init(path: "JointDecisionv3.mlmodelc/weights/weight.bin", bytes: 12642764, sha256: "abd066972f828d455829d23cc66fac00d1237db038e6a123688641262fe30288"),
            .init(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "cddfed0fa7cfb7139106cca9c20cfe450d834c386b5d532a67f2c2534db6f8b8"),
            .init(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 493, sha256: "6fb9f873ce62c871de5549e3a02ebbf7f48545a4e92d6d32ed9cb77c3ef77ba2"),
            .init(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2953, sha256: "97916187369c4ca390bf0914c6dfeff4b989b8ca7df2346716b76b28ae311540"),
            .init(path: "Preprocessor.mlmodelc/model.mil", bytes: 26312, sha256: "c9986cf3be10807986ed27d21c8b9fc99b093e878ed40782ada9de9b50c196f1"),
            .init(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 592384, sha256: "d374edc6e5cdb6e0429cfee7cc43b3a899150c3c3ebc24edcfb460046a3a9bf1"),
            .init(path: "decoding.json", bytes: 40, sha256: "83b9df70f5685bdc21653bd01d2df4100bcd64e0d26be189f9e323aa1eb18989"),
            .init(path: "parakeet_v3_vocab.json", bytes: 143080, sha256: "3c278905d679b4b3e6b7be337edb8f9c0fce73a3708d5fe7a4a3bc7a12e719e1"),
        ]
    )
}
