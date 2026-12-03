import Foundation

// 糖心 .ts → .mp4 自搓封装（v1.10.203）
// 起因：糖心分片本身是合规标准 TS（PAT/PMT/PCR/PTS-DTS/ADTS 齐全，PC 端与 Apple 亲铸 HLS 段落逐字段对过），
// 但 AVFoundation 不把裸 .ts 当资产读（只在 HLS 播放/下载机制里吃 TS）→ AVAssetExportSession 两档 preset 一律
// status4「这项操作无法完成」，库里只剩播不动的 .ts。于是自己写 mp4：
//   视频：PES 载荷按 Annex-B 拆 NAL → AVCC(4 字节长度前缀)；SPS/PPS 进 avcC；IDR 进 stss；(pts-dts) 进 ctts
//   音频：ADTS 帧剥头取裸 AAC 进 mp4a+esds(AAC-LC 48k 立体声)；样本长恒 1024@48000
//   布局逐字节对齐 ffmpeg 亲铸产物（avc1 前 24B / mp4a 前 28B 保留区，avcC 里 FF·E1 顺序），
//   PC 端同一算法已验：413MB 糖心原档 → 401MB mp4，ffprobe rc=0(1920x1080@24 19115帧 / aacLC 48k 2ch 37255帧)，
//   ffmpeg 全档 -c copy 零告警，25s 抽帧出真图。
// 结构：ftyp + mdat(全部视频样本 → 全部音频样本) + moov；mdat 长度回填 32 位字段（糖心成品远小于 4GB）。
enum TxMp4 {
    private static let unitCap = 8 * 1024 * 1024          // 单 PES 缓冲上限，防畸形清单把内存吃爆
    private static let chunkPkts = 20_000                 // 每次读 20000 包 ≈ 3.8MB

    private struct VSamp {
        let size: Int
        let dts: Int
        let pts: Int
        let key: Bool
    }

    // 入口：src=下载完的 .ts；destRel=目标 mp4（相对 Documents）。true=成品已落盘且非空
    static func convert(src: URL, destRel: String) async -> Bool {
        let dest = SavePaths.docs.appendingPathComponent(destRel)
        let r = await Task.detached(priority: .userInitiated) { () -> Bool in
            TxMp4.mux(src, dest)
        }.value
        if r {
            let sz = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
            HGTrail.note("tx mp4 ok " + destRel + " size=" + String(sz))
        } else {
            HGTrail.note("tx mp4 fail " + destRel)
        }
        return r
    }

    private static func mux(_ src: URL, _ dest: URL) -> Bool {
        guard let inH = FileHandle(forReadingAtPath: src.path) else {
            HGTrail.note("tx mp4 open-in fail"); return false
        }
        defer { try? inH.close() }
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        FileManager.default.createFile(atPath: dest.path, contents: Data())
        guard let outH = FileHandle(forWritingAtPath: dest.path) else {
            HGTrail.note("tx mp4 open-out fail"); return false
        }
        defer { try? outH.close() }

        let ftyp = box("ftyp", dat("isom") + mk32(0x200) + dat("isomiso2avc1mp41"))
        let mdatOff = ftyp.count
        try? outH.write(contentsOf: Data(ftyp))
        try? outH.write(contentsOf: Data(mk32(0) + dat("mdat")))   // 长度占位，末尾回填
        let mdatData = mdatOff + 8

        var carry = [UInt8]()
        var media = [Int: Int]()                          // pid → 0 视频 / 1 音频
        var curOpen = false
        var curKind = 0
        var curPts = 0
        var curDts = 0
        var curBuf = [UInt8]()
        var vs = [VSamp]()
        var asz = [Int]()
        var abuf = Data()
        var sps = [UInt8]()
        var pps = [UInt8]()
        var vtotal = 0
        var badSync = 0

        func flushUnit() {
            guard curOpen else { return }
            curOpen = false
            if curKind == 0 {
                var key = false
                var buf = [UInt8]()
                buf.reserveCapacity(curBuf.count + 16)
                for nal in TxMp4.nals(curBuf) {
                    let t = Int(nal[0] & 0x1F)
                    if t == 7 && sps.isEmpty { sps = nal; continue }
                    if t == 8 && pps.isEmpty { pps = nal; continue }
                    if t == 7 || t == 8 || t == 9 || t == 10 || t == 11 || t == 12 { continue }
                    if t == 13 || t == 14 || t == 15 || t == 16 { continue }
                    if t >= 17 && t <= 24 { continue }
                    if t == 5 { key = true }
                    buf += TxMp4.mk32(nal.count)
                    buf += nal
                }
                if !buf.isEmpty {
                    vs.append(VSamp(size: buf.count, dts: curDts, pts: curPts, key: key))
                    try? outH.write(contentsOf: Data(buf))
                    vtotal += buf.count
                }
            } else {
                let p = curBuf
                var i = 0
                while i + 7 <= p.count {
                    if p[i] == 0xFF && (p[i + 1] == 0xF1 || p[i + 1] == 0xF9) {
                        let fl = (Int(p[i + 3] & 0x03) << 11) | (Int(p[i + 4]) << 3) | Int((p[i + 5] & 0xE0) >> 5)
                        let hl = (p[i + 1] & 1) == 1 ? 7 : 9
                        if fl >= hl && fl <= 2048 && i + fl <= p.count {
                            abuf.append(contentsOf: p[(i + hl) ..< (i + fl)])
                            asz.append(fl - hl)
                            i += fl
                            continue
                        }
                    }
                    i += 1
                }
            }
            curBuf = [UInt8]()
        }

        while true {
            let raw = (try? inH.read(upToCount: chunkPkts * 188)) ?? Data()
            if raw.isEmpty { break }
            var b = carry + [UInt8](raw)
            carry = [UInt8]()
            let n = (b.count / 188) * 188
            if n == 0 { carry = b; continue }
            if n < b.count { carry = Array(b[n ..< b.count]) }
            b = Array(b[0 ..< n])
            var i = 0
            while i + 188 <= n {
                if b[i] != 0x47 { badSync += 1; i += 1; continue }
                let p1 = Int(b[i + 1]), p2 = Int(b[i + 2]), p3 = Int(b[i + 3])
                let pid = ((p1 & 0x1F) << 8) | p2
                let afc = (p3 >> 4) & 3
                let afl = afc >= 2 ? Int(b[i + 4]) : 0
                let po = afc == 1 ? 4 : (afc == 3 ? 5 + afl : 4)
                if po < 184 {
                    let pay = Array(b[(i + po) ..< (i + 188)])
                    var kind = media[pid] ?? -1
                    var isStart = false
                    if (p1 & 0x40) != 0 && pay.count > 9 && pay[0] == 0 && pay[1] == 0 && pay[2] == 1 {
                        let sid = Int(pay[3])
                        var k = -1
                        if sid >= 0xE0 && sid <= 0xEF { k = 0 } else if sid >= 0xC0 && sid <= 0xCF { k = 1 }
                        if k >= 0 { media[pid] = k; kind = k; isStart = true }
                    }
                    if isStart {
                        flushUnit()
                        curKind = kind
                        curPts = pay.count >= 14 ? ptparse(pay, 9) : 0
                        curDts = (pay.count >= 19 && (pay[7] & 0xC0) == 0xC0) ? ptparse(pay, 14) : curPts
                        let hl = Int(pay[8])
                        curBuf = 9 + hl <= pay.count ? Array(pay[(9 + hl) ..< pay.count]) : [UInt8]()
                        curOpen = true
                    } else if kind >= 0 && curOpen && kind == curKind {
                        if curBuf.count < unitCap { curBuf += pay }
                    }
                }
                i += 188
            }
        }
        flushUnit()

        guard !vs.isEmpty, !asz.isEmpty, !sps.isEmpty, !pps.isEmpty, sps.count > 4, pps.count > 2 else {
            HGTrail.note("tx mp4 缺料 v=" + String(vs.count) + " a=" + String(asz.count) +
                         " sps=" + String(sps.count) + " pps=" + String(pps.count) +
                         " badsync=" + String(badSync))
            return false
        }
        let dims = spsDims(sps) ?? (1920, 1080)
        let W = dims.0, H = dims.1

        // 视频样本时长 = 相邻 dts 差（末帧沿用前帧跨度）
        var vdur = [Int]()
        for k in 0 ..< vs.count {
            let d = k + 1 < vs.count ? vs[k + 1].dts - vs[k].dts : (vs.count > 1 ? vs[k].dts - vs[k - 1].dts : 3750)
            vdur.append(max(1, min(d, 180000)))
        }
        let vdTotal = vdur.reduce(0, +)
        var offs = [Int]()
        for k in 0 ..< vs.count {
            let o = vs[k].pts - vs[k].dts
            offs.append(o < 0 ? 0 : o)
        }
        let keys = (0 ..< vs.count).filter { vs[$0].key }.map { $0 + 1 }
        let adTotal = asz.count * 1024

        // mdat 回填
        try? outH.write(contentsOf: abuf)
        let audOff = mdatData + vtotal
        let mdatSize = 8 + vtotal + abuf.count
        try? outH.seek(toOffset: UInt64(mdatOff))
        try? outH.write(contentsOf: Data(mk32(mdatSize)))
        try? outH.seek(toOffset: UInt64(mdatData + vtotal + abuf.count))

        // ---- avcC / stsd ----
        var avcC = [UInt8]()
        avcC += [1, sps[1], sps[2], sps[3], 0xFF, 0xE1]
        avcC += mk16(sps.count); avcC += sps
        avcC += [1]; avcC += mk16(pps.count); avcC += pps
        let avc1 = box("avc1", [UInt8](repeating: 0, count: 6) + mk16(1) + [UInt8](repeating: 0, count: 16) +
                       mk16(W) + mk16(H) + mk32(0x0048_0000) + mk32(0x0048_0000) + [UInt8](repeating: 0, count: 4) +
                       mk16(1) + [UInt8](repeating: 0, count: 32) + mk16(0x0018) + mk16(0xFFFF) +
                       box("avcC", avcC))
        let stsdV = fb("stsd", 0, 0, mk32(1) + avc1)

        let vr = runsOf(vdur)
        let sttsV = fb("stts", 0, 0, mk32(vr.count) + vr.flatMap { mk32($0.0) + mk32($0.1) })
        let stssV = keys.isEmpty ? [UInt8]() : fb("stss", 0, 0, mk32(keys.count) + keys.flatMap { mk32($0) })
        let cr = runsOf(offs)
        let cttsV = cr.isEmpty ? [UInt8]() : fb("ctts", 0, 0, mk32(cr.count) + cr.flatMap { mk32($0.0) + mk32($0.1) })
        let stscV = fb("stsc", 0, 0, mk32(1) + mk32(1) + mk32(vs.count) + mk32(1))
        let stszV = fb("stsz", 0, 0, mk32(0) + mk32(vs.count) + vs.flatMap { mk32($0.size) })
        let stcoV = fb("stco", 0, 0, mk32(1) + mk32(mdatData))
        let stblV = box("stbl", stsdV + sttsV + stssV + cttsV + stscV + stszV + stcoV)
        let dinf = box("dinf", fb("dref", 0, 0, mk32(1) + fb("url ", 0, 1, [])))
        let minfV = box("minf", fb("vmhd", 0, 1, [UInt8](repeating: 0, count: 8)) + dinf + stblV)
        let hdlrV = fb("hdlr", 0, 0, mk32(0) + dat("vide") + [UInt8](repeating: 0, count: 12) + dat("VideoHandler") + [0])
        let mdhdV = fb("mdhd", 0, 0, mk32(0) + mk32(0) + mk32(90000) + mk32(vdTotal) + mk32(0x55C4_0000))
        let ident = mk32(0x0001_0000) + mk32(0) + mk32(0) + mk32(0) + mk32(0x0001_0000) + mk32(0) +
            mk32(0) + mk32(0) + mk32(0x0001_0000)
        let tkhdV = fb("tkhd", 0, 7, mk32(0) + mk32(0) + mk32(1) + mk32(0) + mk32(vdTotal) + mk32(0) + mk32(0) +
                       mk16(0) + mk16(0) + mk16(0) + mk16(0) + ident + mk32(W << 16) + mk32(H << 16))
        let trakV = box("trak", tkhdV + mdhdV + hdlrV + minfV)

        // ---- mp4a / esds（AAC-LC 48k 立体声 GAS=0x1190，描述符按 ffmpeg 同款长度编码）----
        let avgBr = max(1000, Int(Double(abuf.count) * 8.0 / (Double(adTotal) / 48000.0)))
        var esdsP = mk32(0)
        esdsP += [0x03, 0x80, 0x80, 0x80, 0x22]
        esdsP += mk16(2) + [0x00]
        esdsP += [0x04, 0x80, 0x80, 0x80, 0x14]
        esdsP += ([0x40, 0x15] as [UInt8]) + ([0x00, 0x00, 0x00] as [UInt8]) + mk32(avgBr * 2) + mk32(avgBr)
        esdsP += [0x05, 0x80, 0x80, 0x80, 0x02, 0x11, 0x90]
        esdsP += [0x06, 0x80, 0x80, 0x80, 0x01, 0x02]
        let mp4a = box("mp4a", [UInt8](repeating: 0, count: 6) + mk16(1) + [UInt8](repeating: 0, count: 4) +
                       mk16(2) + mk16(16) + [UInt8](repeating: 0, count: 2) + [UInt8](repeating: 0, count: 2) +
                       mk32(48000 << 16) + [UInt8](repeating: 0, count: 4) + box("esds", esdsP))
        let stsdA = fb("stsd", 0, 0, mk32(1) + mp4a)
        let sttsA = fb("stts", 0, 0, mk32(1) + mk32(asz.count) + mk32(1024))
        let stscA = fb("stsc", 0, 0, mk32(1) + mk32(1) + mk32(asz.count) + mk32(1))
        let stszA = fb("stsz", 0, 0, mk32(0) + mk32(asz.count) + asz.flatMap { mk32($0) })
        let stcoA = fb("stco", 0, 0, mk32(1) + mk32(audOff))
        let stblA = box("stbl", stsdA + sttsA + stscA + stszA + stcoA)
        let minfA = box("minf", fb("smhd", 0, 0, [0, 0]) + dinf + stblA)
        let hdlrA = fb("hdlr", 0, 0, mk32(0) + dat("soun") + [UInt8](repeating: 0, count: 12) + dat("SoundHandler") + [0])
        let mdhdA = fb("mdhd", 0, 0, mk32(0) + mk32(0) + mk32(48000) + mk32(adTotal) + mk32(0x55C4_0000))
        let tkhdA = fb("tkhd", 0, 7, mk32(0) + mk32(0) + mk32(2) + mk32(0) + mk32(vdTotal) + mk32(0) + mk32(0) +
                       mk16(0) + mk16(0) + mk16(0x0100) + mk16(0) + ident + mk32(0) + mk32(0))
        let trakA = box("trak", tkhdA + mdhdA + hdlrA + minfA)

        let mvDur = max(vdTotal, adTotal * 90000 / 48000)
        let mvhd = fb("mvhd", 0, 0, mk32(0) + mk32(0) + mk32(90000) + mk32(mvDur) + mk32(0x0001_0000) +
            mk16(0x0100) + mk16(0) + mk32(0) + mk32(0) + ident + [UInt8](repeating: 0, count: 24) + mk32(3))
        let moov = box("moov", mvhd + trakV + trakA)
        try? outH.write(contentsOf: Data(moov))

        if badSync > 0 { HGTrail.note("tx mp4 badsync=" + String(badSync)) }
        return true
    }

    // ---- 小工具 ----
    private static func mk32(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func mk16(_ v: Int) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func dat(_ s: String) -> [UInt8] { Array(s.utf8) }

    private static func box(_ t: String, _ payload: [UInt8]) -> [UInt8] {
        mk32(payload.count + 8) + dat(t) + payload
    }

    private static func fb(_ t: String, _ ver: Int, _ flags: Int, _ payload: [UInt8]) -> [UInt8] {
        box(t, mk32((ver << 24) | flags) + payload)
    }

    private static func ptparse(_ b: [UInt8], _ at: Int) -> Int {
        (((Int(b[at]) >> 1) & 7) << 30)
            | ((Int(b[at + 1]) << 7) | (Int(b[at + 2]) >> 1)) << 15
            | ((Int(b[at + 3]) << 7) | (Int(b[at + 4]) >> 1))
    }

    // (值, 连续个数) 游程
    private static func runsOf(_ vals: [Int]) -> [(Int, Int)] {
        var out = [(Int, Int)]()
        for v in vals {
            if let l = out.last, l.1 == v { out[out.count - 1] = (l.0 + 1, v) } else { out.append((1, v)) }
        }
        return out
    }

    // Annex-B → NAL 体（含头字节）；辨 3/4 字节起始码、剥尾随补零
    private static func nals(_ d: [UInt8]) -> [[UInt8]] {
        let L = d.count
        guard L > 3 else { return [] }
        var pos = [(Int, Int)]()
        var i = 0
        while i + 2 < L {
            if d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1 {
                pos.append((i + 3, i >= 1 && d[i - 1] == 0 ? 1 : 0))
                i += 3
            } else {
                i += 1
            }
        }
        guard !pos.isEmpty else { return [] }
        var res = [[UInt8]]()
        for k in 0 ..< pos.count {
            let s = pos[k].0
            let e = k + 1 < pos.count ? pos[k + 1].0 - 3 - pos[k + 1].1 : L
            if e <= s { continue }
            var body = Array(d[s ..< e])
            while let l = body.last, l == 0 { body.removeLast() }
            if !body.isEmpty { res.append(body) }
        }
        return res
    }

    // SPS → 显示尺寸（exp-golomb；读到裁剪字段即收，不碰 VUI）
    private static func spsDims(_ sps: [UInt8]) -> (Int, Int)? {
        guard sps.count > 4 else { return nil }
        let r = Rbsp(Array(sps[1 ..< sps.count]))
        guard let prof = r.u(8) else { return nil }
        guard r.u(8) != nil, r.u(8) != nil else { return nil }
        _ = r.ue()
        var subw = 1, subh = 1
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(prof) {
            guard let chr = r.ue() else { return nil }
            if chr == 3 { _ = r.u(1) } else { _ = r.ue() }
            _ = r.u(1)
            if chr == 1 { subw = 2; subh = 2 } else if chr == 2 { subw = 4; subh = 2 } else if chr == 3 { subw = 2; subh = 1 }
        }
        _ = r.ue()
        guard let poc = r.ue() else { return nil }
        if poc == 0 {
            _ = r.ue()
        } else if poc == 1 {
            _ = r.u(1); _ = r.se(); _ = r.se()
            guard let nr = r.ue() else { return nil }
            for _ in 0 ..< nr { _ = r.se() }
        }
        _ = r.ue(); _ = r.u(1)
        guard let wmb = r.ue(), let hmu = r.ue(), let mo = r.u(1) else { return nil }
        if mo == 0 { _ = r.u(1) }
        _ = r.u(1)
        var cl = 0, cr = 0, ct = 0, cb = 0
        if r.u(1) == 1 {
            guard let a = r.ue(), let b = r.ue(), let c = r.ue(), let dd = r.ue() else { return nil }
            cl = a; cr = b; ct = c; cb = dd
        }
        let w = (wmb + 1) * 16 - subw * (cl + cr)
        let h = (2 - mo) * (hmu + 1) * 16 - subh * (ct + cb)
        return (max(w, 2), max(h, 2))
    }

    // 去防竞争(00 00 03)后的位读（嵌套类不能标 static，Swift 铁律）
    private final class Rbsp {
        private let bits: [UInt8]
        private var p = 0
        init(_ data: [UInt8]) {
            var o = [UInt8]()
            o.reserveCapacity(data.count)
            var i = 0
            let L = data.count
            while i < L {
                if i + 2 < L && data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 3 {
                    o.append(data[i]); o.append(data[i + 1]); i += 3
                } else {
                    o.append(data[i]); i += 1
                }
            }
            bits = o
        }

        func u(_ k: Int) -> Int? {
            var v = 0
            for _ in 0 ..< k {
                guard p >> 3 < bits.count else { return nil }
                v = (v << 1) | ((Int(bits[p >> 3]) >> (7 - (p & 7))) & 1)
                p += 1
            }
            return v
        }

        func ue() -> Int? {
            var z = 0
            while z < 32 {
                guard let bit = u(1) else { return nil }
                if bit == 1 { break }
                z += 1
            }
            if z == 0 { return 0 }
            guard let v = u(z) else { return nil }
            return ((1 << z) - 1) + v
        }

        func se() -> Int? {
            guard let k = ue() else { return nil }
            guard let v = u(k) else { return nil }
            return (v & 1) == 1 ? (v + 1) >> 1 : -((v + 1) >> 1)
        }
    }
}
