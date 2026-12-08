import Foundation

/// Pure-Swift SM3 + RC4 `a_bogus` signer for Douyin's web detail API (`/aweme/v1/web/aweme/detail/`).
enum DouyinABogusSigner {
    static let webDetailEndpoint = "https://www.douyin.com/aweme/v1/web/aweme/detail/"
    static let webDetailUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.212 Safari/537.36"

    private static let browserFingerprint = "1536|742|1536|864|0|0|0|0|1536|864|1536|864|1536|742|24|24|MacIntel"
    private static let alphabet: [UInt8] = Array("Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe".utf8)
    private static let sm3InitialState: [UInt32] = [
        1_937_774_191,
        1_226_093_241,
        388_252_375,
        3_666_478_592,
        2_842_636_476,
        372_324_522,
        3_817_729_613,
        2_969_243_214
    ]
    private static let userAgentCode: [UInt8] = [
        76, 98, 15, 131, 97, 245, 224, 133,
        122, 199, 241, 166, 79, 34, 90, 191,
        128, 126, 122, 98, 66, 11, 14, 40,
        49, 110, 110, 173, 67, 96, 138, 252
    ]

    static func buildWebDetailQuery(
        awemeId: String,
        uifid: String? = nil,
        verifyFp: String? = nil,
        msToken: String? = nil
    ) -> String {
        var params: [(String, String)] = [
            ("device_platform", "webapp"),
            ("aid", "6383"),
            ("channel", "channel_pc_web"),
            ("pc_client_type", "1"),
            ("version_code", "290100"),
            ("version_name", "29.1.0"),
            ("cookie_enabled", "true"),
            ("screen_width", "1920"),
            ("screen_height", "1080"),
            ("browser_language", "zh-CN"),
            ("browser_platform", "Win32"),
            ("browser_name", "Chrome"),
            ("browser_version", "130.0.0.0"),
            ("browser_online", "true"),
            ("engine_name", "Blink"),
            ("engine_version", "130.0.0.0"),
            ("os_name", "Windows"),
            ("os_version", "10"),
            ("cpu_core_num", "12"),
            ("device_memory", "8"),
            ("platform", "PC"),
            ("downlink", "10"),
            ("effective_type", "4g"),
            ("from_user_page", "1"),
            ("locate_query", "false"),
            ("need_time_list", "1"),
            ("pc_libra_divert", "Windows"),
            ("publish_video_strategy_type", "2"),
            ("round_trip_time", "0"),
            ("show_live_replay_strategy", "1"),
            ("time_list_query", "0"),
            ("whale_cut_token", ""),
            ("update_version_code", "170400"),
            ("msToken", msToken ?? ""),
            ("aweme_id", awemeId)
        ]

        if let uifid, !uifid.isEmpty {
            params.append(("uifid", uifid))
        }
        if let verifyFp, !verifyFp.isEmpty {
            params.append(("verifyFp", verifyFp))
            params.append(("fp", verifyFp))
        }

        return params.map { key, value in
            "\(queryEscape(key))=\(queryEscape(value))"
        }.joined(separator: "&")
    }

    static func sign(
        query: String,
        method: String = "GET",
        startedMs: Int64? = nil,
        finishedMs: Int64? = nil,
        random1: Int? = nil,
        random2: Int? = nil,
        random3: Int? = nil
    ) -> String {
        let r1 = random1 ?? Int.random(in: 0..<10_000)
        let r2 = random2 ?? Int.random(in: 0..<10_000)
        let r3 = random3 ?? Int.random(in: 0..<10_000)
        let started = startedMs ?? Int64(Date().timeIntervalSince1970 * 1000.0)
        let finished = finishedMs ?? (started + Int64(4 + (r1 % 5)))

        let paramsHash = doubleSM3(query + "cus")
        let methodHash = doubleSM3(method + "cus")

        var payload: [UInt8] = [
            44,
            UInt8((finished >> 24) & 0xFF),
            0, 0, 0, 0,
            24,
            paramsHash[21],
            methodHash[21],
            0,
            userAgentCode[23],
            UInt8((finished >> 16) & 0xFF),
            0, 0, 0,
            1,
            0,
            239,
            paramsHash[22],
            methodHash[22],
            userAgentCode[24],
            UInt8((finished >> 8) & 0xFF),
            0, 0, 0, 0,
            UInt8(finished & 0xFF),
            0, 0,
            14,
            UInt8((started >> 24) & 0xFF),
            UInt8((started >> 16) & 0xFF),
            0,
            UInt8((started >> 8) & 0xFF),
            3,
            UInt8((finished >> 32) & 0xFF),
            1,
            UInt8((started >> 32) & 0xFF),
            1,
            UInt8(browserFingerprint.utf8.count),
            0, 0, 0
        ]

        var checksum: UInt8 = 0
        for byte in payload {
            checksum ^= byte
        }
        payload.append(contentsOf: browserFingerprint.utf8)
        payload.append(checksum)

        var output = randomGroup(r1, extra1: 1, extra2: 2, extra3: 5, extra4: 45 & 170)
        output.append(contentsOf: randomGroup(r2, extra1: 1, extra2: 0, extra3: 0, extra4: 0))
        output.append(contentsOf: randomGroup(r3, extra1: 1, extra2: 0, extra3: 5, extra4: 0))
        output.append(contentsOf: rc4(payload))
        return customBase64Encode(output)
    }

    static func queryEscape(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func sm3(_ message: [UInt8]) -> [UInt8] {
        var padded = message
        let bitLength = UInt64(padded.count) * 8
        padded.append(0x80)
        while padded.count % 64 != 56 {
            padded.append(0)
        }
        var bigEndianLength = bitLength.bigEndian
        withUnsafeBytes(of: &bigEndianLength) { raw in
            padded.append(contentsOf: raw)
        }

        var state = sm3InitialState
        var offset = 0
        while offset < padded.count {
            var words = [UInt32](repeating: 0, count: 68)
            for i in 0..<16 {
                let idx = offset + i * 4
                words[i] = (UInt32(padded[idx]) << 24)
                    | (UInt32(padded[idx + 1]) << 16)
                    | (UInt32(padded[idx + 2]) << 8)
                    | UInt32(padded[idx + 3])
            }
            for i in 16..<68 {
                let x = words[i - 16] ^ words[i - 9] ^ rotateLeft(words[i - 3], by: 15)
                words[i] = sm3P1(x) ^ rotateLeft(words[i - 13], by: 7) ^ words[i - 6]
            }

            var expanded = [UInt32](repeating: 0, count: 64)
            for i in 0..<64 {
                expanded[i] = words[i] ^ words[i + 4]
            }

            var a = state[0]
            var b = state[1]
            var c = state[2]
            var d = state[3]
            var e = state[4]
            var f = state[5]
            var g = state[6]
            var h = state[7]

            for i in 0..<64 {
                let t: UInt32 = i < 16 ? 0x79CC_4519 : 0x7A87_9D8A
                let a12 = rotateLeft(a, by: 12)
                let ss1 = rotateLeft(a12 &+ e &+ rotateLeft(t, by: UInt32(i % 32)), by: 7)
                let ss2 = ss1 ^ a12

                let ff: UInt32 = i < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c))
                let gg: UInt32 = i < 16 ? (e ^ f ^ g) : ((e & f) | ((~e) & g))

                let tt1 = ff &+ d &+ ss2 &+ expanded[i]
                let tt2 = gg &+ h &+ ss1 &+ words[i]
                d = c
                c = rotateLeft(b, by: 9)
                b = a
                a = tt1
                h = g
                g = rotateLeft(f, by: 19)
                f = e
                e = sm3P0(tt2)
            }

            state[0] ^= a
            state[1] ^= b
            state[2] ^= c
            state[3] ^= d
            state[4] ^= e
            state[5] ^= f
            state[6] ^= g
            state[7] ^= h

            offset += 64
        }

        var digest = [UInt8](repeating: 0, count: 32)
        for i in 0..<8 {
            let word = state[i]
            digest[i * 4] = UInt8((word >> 24) & 0xFF)
            digest[i * 4 + 1] = UInt8((word >> 16) & 0xFF)
            digest[i * 4 + 2] = UInt8((word >> 8) & 0xFF)
            digest[i * 4 + 3] = UInt8(word & 0xFF)
        }
        return digest
    }

    private static func doubleSM3(_ value: String) -> [UInt8] {
        sm3(sm3(Array(value.utf8)))
    }

    private static func rotateLeft(_ value: UInt32, by count: UInt32) -> UInt32 {
        let shift = count & 31
        if shift == 0 { return value }
        return (value << shift) | (value >> (32 - shift))
    }

    private static func sm3P0(_ x: UInt32) -> UInt32 {
        x ^ rotateLeft(x, by: 9) ^ rotateLeft(x, by: 17)
    }

    private static func sm3P1(_ x: UInt32) -> UInt32 {
        x ^ rotateLeft(x, by: 15) ^ rotateLeft(x, by: 23)
    }

    private static func randomGroup(
        _ value: Int,
        extra1: UInt8,
        extra2: UInt8,
        extra3: UInt8,
        extra4: UInt8
    ) -> [UInt8] {
        let low = UInt8(value & 0xFF)
        let high = UInt8((value >> 8) & 0xFF)
        return [
            (low & 170) | extra1,
            (low & 85) | extra2,
            (high & 170) | extra3,
            (high & 85) | extra4
        ]
    }

    private static func rc4(_ plaintext: [UInt8]) -> [UInt8] {
        var state = Array(0..<256).map { UInt8($0) }
        var j = 0
        let keyByte = Int(Character("y").asciiValue ?? 121)
        for i in 0..<256 {
            j = (j + Int(state[i]) + keyByte) & 0xFF
            state.swapAt(i, j)
        }

        j = 0
        var result = [UInt8](repeating: 0, count: plaintext.count)
        for (idx, value) in plaintext.enumerated() {
            let i = (idx + 1) & 0xFF
            j = (j + Int(state[i])) & 0xFF
            state.swapAt(i, j)
            let k = (Int(state[i]) + Int(state[j])) & 0xFF
            result[idx] = state[k] ^ value
        }
        return result
    }

    private static func customBase64Encode(_ bytes: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(((bytes.count + 2) / 3) * 4)

        var idx = 0
        while idx < bytes.count {
            var number = Int(bytes[idx]) << 16
            if idx + 1 < bytes.count {
                number |= Int(bytes[idx + 1]) << 8
            }
            if idx + 2 < bytes.count {
                number |= Int(bytes[idx + 2])
            }

            out.append(alphabet[(number >> 18) & 63])
            out.append(alphabet[(number >> 12) & 63])
            if idx + 1 < bytes.count {
                out.append(alphabet[(number >> 6) & 63])
            }
            if idx + 2 < bytes.count {
                out.append(alphabet[number & 63])
            }
            idx += 3
        }

        while out.count % 4 != 0 {
            out.append(UInt8(ascii: "="))
        }
        return String(bytes: out, encoding: .ascii) ?? ""
    }
}
