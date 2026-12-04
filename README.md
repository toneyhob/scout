<p align="center">
  <img src="web/public/logo.svg" width="96" height="96" alt="SCOUT logo">
</p>

<h1 align="center">SCOUT</h1>

<p align="center">Scenario Capture, Observation &amp; UI Testing<br>
ดู network request และ Firebase event ของแอปบน tvOS / iOS Simulator แบบสด โดยไม่ต้องแก้โค้ดแอป</p>

---

SCOUT เป็นเครื่องมือ QA ที่รันบนเครื่อง Mac ของเราเอง เปิดแอปใน Simulator ผ่าน SCOUT แล้วดูผลบนหน้าเว็บที่ `http://127.0.0.1:7420` ได้ทันที ไม่ต้องตั้ง proxy ไม่ต้องติดตั้ง certificate และไม่ต้องเพิ่ม SDK ลงในแอป

## ทำอะไรได้บ้าง

**Network**
- ดู request ทุกตัวของแอปแบบสด แยกหมวด API / รูปภาพ / Analytics / โฆษณา / วิดีโอ / อื่นๆ
- กรองตาม host, method, status หรือค้นจาก path และชื่อ GraphQL operation
- ดู header และ body (JSON / GraphQL ไม่เกิน 1 MB ต่อ request) โดยซ่อน Authorization และ Cookie เป็นค่าเริ่มต้น
- Copy as cURL และ Export HAR ไปเปิดใน Proxyman หรือ Charles ได้
- เส้นคั่นตามหน้าจอ: request แต่ละตัวอยู่ใต้หน้าที่เรียกมัน (นับจาก `viewWillAppear` และตั้งชื่อจาก Firebase `screen_view`)
- หยุดชั่วคราว และดูเฉพาะ request ที่ error

**Firebase Events**
- timeline ของ event ที่แอปเรียก `logEvent` พร้อม params
- event อัตโนมัติของ SDK (`session_start`, `user_engagement`, `first_open`) เมื่อเปิดแอปแบบ Firebase DebugView
- User ID, user properties และ default params ล่าสุดที่แอปตั้ง
- เส้นคั่นเมื่อแอปเรียก `resetAnalyticsData` (เช่น ออกจากระบบ)
- กรองตามชื่อ event ค้นหา และ Export JSON

**จัดการ Simulator**
- เลือก Simulator (tvOS หรือ iOS) และแอปที่ติดตั้งอยู่ หรือ build จาก DerivedData แล้วกดเปิดผ่าน SCOUT ทีเดียว
- เลือกได้ว่าจะล้างรายการเดิมเมื่อเปิดใหม่หรือไม่ และจะเปิด Firebase DebugView หรือไม่

## ทำงานอย่างไร

```
App in Simulator + ScoutProbe.dylib  ──WebSocket──▶  scout-host (127.0.0.1:7420)  ◀──WebSocket/REST──  Web UI
  hooks: URLSession, FIRAnalytics,                    stores rows and events,
         UIViewController                             runs simctl and log stream
```

- **Probe** (`Sources/Probe`) เป็น dylib ที่ Host ใส่เข้าไปตอนเปิดแอปด้วย `DYLD_INSERT_LIBRARIES` แล้ว hook แบบอ่านอย่างเดียว แอปได้ response เหมือนเดิมทุก byte
- **Host** (`Sources/Host`) เป็น server ด้วย Hummingbird ที่ฟังเฉพาะ `127.0.0.1` รับข้อมูลจาก probe ส่งต่อให้หน้าเว็บ และสั่ง `simctl`
- **Web UI** (`web/`) เป็น Svelte 5 + Vite

## เริ่มใช้งาน

ต้องมี macOS บน Apple silicon, Xcode (tvOS และ iOS Simulator SDK), Swift 6 และ Node 22 ขึ้นไป

```bash
scripts/build-probe.sh                            # probe สำหรับ tvOS และ iOS + scout-host
cd web && npm install && npm run build && cd ..   # หน้าเว็บ → web/dist
.build/debug/scout-host serve --builds /path/to/YourApp/DerivedData
```

เปิด http://127.0.0.1:7420 เลือก Simulator กับแอป แล้วกด **เปิดแอปผ่าน SCOUT** จากนั้นใช้งานแอปใน Simulator.app ตามปกติ

ตัวเลือกของ `serve` และรายละเอียดอื่นอยู่ใน [docs/running.md](docs/running.md)

## ใช้กับแอปของเรา

- แอปต้อง build สำหรับ Simulator (arm64) ใช้กับเครื่องจริงไม่ได้ เพราะเครื่องจริงไม่อนุญาตให้ใส่ dylib แบบนี้
- request ต้องผ่าน URLSession ที่สร้างจาก `.default` หรือ `.ephemeral` (Alamofire, Moya, Apollo, Kingfisher ใช้แบบนี้) request ผ่าน `URLSession.shared` จะไม่ขึ้น
- แท็บ Firebase ใช้ได้เมื่อแอปใช้ Firebase Analytics ถ้าไม่ได้ใช้ แท็บนี้จะว่างเฉยๆ
- ชื่อหน้าในเส้นคั่นมาจาก `screen_view` ของ Firebase ถ้าแอปไม่ส่ง จะแสดงชื่อ view controller หรือ route แทน

## เครื่องมือบรรทัดคำสั่ง

```bash
scout-host snapcheck <udid> [--runs 3]   # ถ่าย screenshot ซ้ำเพื่อดูว่าภาพนิ่งพอเทียบได้ไหม
scout-host diff a.png b.png              # เทียบภาพสองภาพ
scout-host stats file.jsonl              # สรุปจากไฟล์ที่บันทึกด้วย serve --log
```

## โครงสร้างโปรเจค

| โฟลเดอร์ | เนื้อหา |
|---|---|
| `Sources/Probe` | dylib ที่ใส่เข้าแอป: hook network, Firebase และหน้าจอ |
| `Sources/Host` | `scout-host`: server, การเก็บรายการ, `simctl`, Firebase debug log |
| `Sources/Shared` | รูปแบบ message ระหว่าง probe กับ Host |
| `web/` | หน้าเว็บ (Svelte 5) |
| `scripts/` | build probe และเปิดแอปจากบรรทัดคำสั่ง |
| `docs/` | วิธีรัน ข้อจำกัด และ spec |

## สถานะ

Phase 1: Network inspector และ Firebase Events ใช้งานได้แล้ว ส่วนแท็บ Snapshots ยังไม่เสร็จ

## เอกสาร

- [docs/running.md](docs/running.md): วิธีรัน ตัวเลือก และข้อจำกัดที่รู้แล้ว
- [docs/handoff.md](docs/handoff.md): spec และแผนงานทั้งหมด
- [docs/phase0-results.md](docs/phase0-results.md): ผลการทดลองช่วงแรก
