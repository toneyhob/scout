import type { Entry } from './entry.ts'

/** The header, app-wide banners and texts the lib modules build. */
export const common = {
  'common.close': { en: 'Close', th: 'ปิด' },
  'common.hidden': { en: '•••• (hidden)', th: '•••• (ซ่อนไว้)' },
  'common.cancelled': { en: 'Cancelled', th: 'ยกเลิก' },

  'common.sidebarHide': { en: 'Hide the Simulator / app panel', th: 'ซ่อนแผง Simulator / แอป' },
  'common.sidebarShow': { en: 'Show the Simulator / app panel', th: 'แสดงแผง Simulator / แอป' },
  'common.themeToLight': { en: 'Switch to light theme', th: 'สลับเป็นธีมสว่าง' },
  'common.themeToDark': { en: 'Switch to dark theme', th: 'สลับเป็นธีมมืด' },
  'common.langToThai': { en: 'Language: English — switch to Thai', th: 'ภาษา: อังกฤษ — เปลี่ยนเป็นภาษาไทย' },
  'common.langToEnglish': { en: 'Language: Thai — switch to English', th: 'ภาษา: ไทย — เปลี่ยนเป็นภาษาอังกฤษ' },

  'common.hostDownBefore': { en: "Can't reach the SCOUT Host — reconnecting. Check that", th: 'ติดต่อ SCOUT Host ไม่ได้ — กำลังเชื่อมต่อใหม่ ตรวจว่า' },
  'common.hostDownAfter': { en: 'is still running', th: 'ยังรันอยู่' },
  'common.launchFailed': { en: "Couldn't open the app: {error}", th: 'เปิดแอปไม่สำเร็จ: {error}' },
  'common.notConnectedTitle': { en: 'The app is not connected', th: 'แอปยังไม่เชื่อมต่อ' },
  'common.notConnectedBody': { en: "— it was opened without SCOUT, so Network and Firebase data won't show", th: '— แอปถูกเปิดโดยไม่ผ่าน SCOUT ข้อมูล Network และ Firebase จะไม่ขึ้น' },

  'common.opening': { en: 'Opening…', th: 'กำลังเปิด…' },
  'common.installAndOpen': { en: 'Install and open with SCOUT', th: 'ติดตั้งและเปิดผ่าน SCOUT' },
  'common.reopen': { en: 'Reopen with SCOUT', th: 'เปิดแอปใหม่ผ่าน SCOUT' },
  'common.open': { en: 'Open with SCOUT', th: 'เปิดแอปผ่าน SCOUT' },

  'common.connected': { en: 'Connected', th: 'เชื่อมต่อแล้ว' },
  'common.openingApp': { en: 'Opening the app…', th: 'กำลังเปิดแอป…' },
  'common.openNotConnected': { en: 'Open, not connected', th: 'เปิดอยู่ แต่ยังไม่เชื่อมต่อ' },
  'common.notOpen': { en: 'Not open', th: 'ยังไม่ได้เปิด' },
  'common.noApp': { en: 'No app selected', th: 'ยังไม่ได้เลือกแอป' },

  'common.recording': { en: 'Recording', th: 'กำลังบันทึก' },
  'common.recordingHint': { en: 'Recording — use the app in the Simulator window', th: 'กำลังบันทึก — ใช้แอปในหน้าต่าง Simulator ได้เลย' },
  'common.playing': { en: 'Playing', th: 'กำลังเล่น' },
  'common.passed': { en: 'Passed', th: 'ผ่าน' },
  'common.failed': { en: 'Failed', th: 'ไม่ผ่าน' },
  'common.error': { en: 'Error', th: 'ผิดพลาด' },
  'common.stopped': { en: 'Stopped', th: 'หยุด' },
  'common.notPlayed': { en: 'Not played', th: 'ยังไม่เล่น' },
  'common.cantPlay': { en: "Couldn't play", th: 'เล่นไม่ได้' },
  'common.nFailed': { en: '{n} failed', th: '{n} ไม่ผ่าน' },
  'common.nPassed': { en: '{n} passed', th: '{n} ผ่าน' },

  'common.groupButton': { en: 'Buttons', th: 'ปุ่ม' },
  'common.groupLink': { en: 'Links', th: 'ลิงก์' },
  'common.groupHeading': { en: 'Headings', th: 'หัวข้อ' },
  'common.groupText': { en: 'Text', th: 'ข้อความ' },
  'common.groupOther': { en: 'Other', th: 'อื่น ๆ' },

  'common.checkTextIs': { en: 'Text is "{text}"', th: 'ข้อความเป็น "{text}"' },
  'common.checkTextContains': { en: 'Text contains "{text}"', th: 'ข้อความมีคำว่า "{text}"' },
  'common.checkVisible': { en: 'Shows {target}', th: 'เห็น {target}' },
  'common.checkFocusIs': { en: 'Focus is on {target}', th: 'โฟกัสอยู่ที่ {target}' },
  'common.checkApiCalled': { en: 'Calls API {api}', th: 'เรียก API {api}' },
  'common.checkNoApiErrors': { en: 'No API errors', th: 'ไม่มี API error' },
  'common.checkEventSent': { en: 'Sends event {event}', th: 'ส่ง event {event}' },

  'common.rerecordAll': { en: 'All steps will be replaced', th: 'step ทั้งหมดจะถูกแทนที่' },
  'common.rerecordFrom': {
    en: 'Step {n} to the end will be replaced — SCOUT plays steps 1–{prev} first, then you record on',
    th: 'step {n} ถึงท้ายจะถูกแทนที่ — SCOUT จะเล่น step 1–{prev} ให้ก่อน แล้วให้บันทึกต่อ',
  },
  'common.leadFailed': {
    en: "The steps before didn't pass at {step} — record on from the current screen; step {from} onward will be replaced",
    th: 'เล่นนำไม่ผ่านที่ {step} — บันทึกต่อจากหน้าจอตอนนี้ได้เลย step {from} เป็นต้นไปจะถูกแทนที่',
  },

  'common.dataRecorded': { en: 'Recorded', th: 'ที่บันทึกไว้' },
  'common.dataReal': { en: 'Real', th: 'จริง' },
  'common.dataLaunch': { en: 'App launch', th: 'การเปิดแอป' },
  'common.dataRealNote': {
    en: 'This test plays on the real API — edits here take effect only when the test\'s "API data" setting is "Recorded"',
    th: 'test นี้ใช้ข้อมูล API จริงอยู่ — ที่แก้ตรงนี้จะใช้ก็ต่อเมื่อตั้ง "ข้อมูล API" ในตั้งค่าของ test เป็น "ที่บันทึกไว้"',
  },
} satisfies Record<`common.${string}`, Entry>
