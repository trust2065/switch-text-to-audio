# Switch Text to Audio

## Run from VS Code

Requirements: macOS 15 or later, Xcode, and the VS Code workspace opened at the repository root.

1. Press **⌘⇧B**.
2. If prompted, select **Build and Run SwitchTextToAudio**.
3. Allow camera access when macOS prompts you.
4. Enter your Fish Audio API key and voice model ID in the app, then save them.
5. Click **開始監控** or press **⇧⌘R** to start monitoring.

The VS Code task builds the app and opens it. If the app is already running, quit it before running the task again so the latest build launches.

## OCR 診斷紀錄

監控時，app 會將每次成功的 OCR 結果以 JSONL 格式寫入：

`~/Library/Application Support/SwitchTextToAudio/ocr-diagnostics.jsonl`

每行是一筆 JSON 紀錄，包含時間、處理時間、信心值，以及依對話框／選單分組的辨識結果。每個結果包含原始文字、信心值、文字框位置（Vision 正規化座標）及是否通過 `0.25` 信心值門檻；選單結果另外記錄是否為反白選項。區域結果可用來判斷是否無文字、只有低信心結果、等待穩定、觸發朗讀、抑制重複內容或沒有反白選項。成功執行但沒有辨識到文字時，也會記錄空結果，方便分析誤判與漏判。

JSONL 診斷檔只保存在本機、不包含影像；原始 OCR 文字可能包含遊戲內容，檔案會持續累積，請在需要時自行檢視或刪除。app 會在畫面顯示記錄路徑或寫入錯誤。

若要提供影像協助調整 OCR，先開始監控，再按相機預覽下方的 **錄影 30 秒**。app 只錄製鏡頭拍到的畫面，不錄桌面或 OCR 面板；可手動停止，否則 30 秒後自動停止。影片以 `.mov` 格式存到 `~/Downloads`，不會上傳；app 會顯示影片儲存位置或錯誤。
