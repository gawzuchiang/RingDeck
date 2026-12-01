# RingDeck

macOS 環形啟動器。按住快捷鍵（預設 ⌥⌘）叫出一圈 App，移到想開的那一格放開就會打開。

## 功能

- **環形啟動器**：自訂項目或顯示執行中的 App，可以在預覽轉盤上直接拖曳排序
- **外觀**：深色／淺色、霧面或純色材質、選取時的圖示主色光暈或實色色塊
- **背景效果**：叫出轉盤時模糊後方畫面（可調模糊程度、飽和度、顆粒感、色調），也可以只調暗或不處理
- **聲音**：六種合成音效主題，可以依位置改變音高
- **檔案轉換**：拖著檔案叫出轉盤、放到中間，就能轉換圖片、影片、音訊、文件格式（SVG 也能轉）
- **壓縮／解壓縮**：ZIP、7Z、TAR.GZ、TAR.XZ、TAR.BZ2、TAR；可以預覽壓縮檔內容（列表／圖像，含圖片、EPS、PDF、SVG 縮圖）
- **忽略名單**：指定的 App 在最前面時不叫出轉盤

## 建置

需要 Xcode（Apple Silicon、macOS 13 以上；新版 SDK 的 SwiftUI 只有 Command Line Tools 會編譯失敗）：

```bash
./build.sh
```

會產生 `build/RingDeck.app`。安裝到應用程式資料夾：

```bash
ditto --norsrc --noextattr build/RingDeck.app /Applications/RingDeck.app
```

### 簽章

鑰匙圈裡有名為「RingDeck Local Signing」的程式碼簽章憑證時，`build.sh` 會用它簽章，這樣每次更新後 macOS 給的權限都會保留；沒有的話會改用臨時（ad-hoc）簽章。

### 選用工具

- 壓縮檔內 EPS 的縮圖需要 Ghostscript：`brew install ghostscript`

## 備註

背景的即時模糊使用了 macOS 未公開的 `CABackdropLayer`，若之後的系統版本拿掉，會自動改用系統霧面效果。
