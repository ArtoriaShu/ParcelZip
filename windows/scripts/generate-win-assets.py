#!/usr/bin/env python3
"""Generate Windows assets for ParcelZip from shared macOS sources:
1. 8-language JSON localization catalogs (windows/ParcelZip.App/Assets/Localization/*.json)
2. 8-language C++ wide-string header for native Explorer ShellExt (windows/ParcelZip.ShellExt/LocalizedMenuStrings.hpp)
3. AppIcon.ico + WinUI / SparsePackage PNG logos from the shared brand kit (shared/assets/brand).

Usage:
    python3 windows/scripts/generate-win-assets.py
"""

from __future__ import annotations

import importlib.util
import json
import re
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
WIN_ROOT = ROOT / "windows"
APP_ASSETS = WIN_ROOT / "ParcelZip.App" / "Assets"
L10N_OUT = APP_ASSETS / "Localization"
SHELLEXT_DIR = WIN_ROOT / "ParcelZip.ShellExt"
SPARSE_ASSETS = SHELLEXT_DIR / "SparsePackage" / "Assets"

LANGS = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es"]

# Windows-specific strings (zh-Hans key -> en, zh-Hant, ja, ko, de, fr, es)
WINDOWS_EXTRA_TRANSLATIONS: dict[str, tuple[str, str, str, str, str, str, str]] = {
    "属性": (
        "Properties",
        "屬性",
        "プロパティ",
        "속성",
        "Eigenschaften",
        "Propriétés",
        "Propiedades",
    ),
    "全部": (
        "All",
        "全部",
        "すべて",
        "전체",
        "Alle",
        "Tout",
        "Todo",
    ),
    "图片": (
        "Images",
        "圖片",
        "画像",
        "이미지",
        "Bilder",
        "Images",
        "Imágenes",
    ),
    "媒体": (
        "Media",
        "媒體",
        "メディア",
        "미디어",
        "Medien",
        "Médias",
        "Multimedia",
    ),
    "文档": (
        "Documents",
        "文件",
        "書類",
        "문서",
        "Dokumente",
        "Documents",
        "Documentos",
    ),
    "压缩包": (
        "Archives",
        "壓縮檔",
        "アーカイブ",
        "압축 파일",
        "Archive",
        "Archives",
        "Archivos comprimidos",
    ),
    "其他": (
        "Other",
        "其他",
        "その他",
        "기타",
        "Andere",
        "Autres",
        "Otros",
    ),
    "显示": (
        "Display",
        "顯示",
        "表示",
        "표시",
        "Anzeige",
        "Affichage",
        "Mostrar",
    ),
    "分组": (
        "Grouping",
        "分組",
        "グループ",
        "그룹",
        "Gruppierung",
        "Regroupement",
        "Agrupación",
    ),
    "不分组": (
        "None",
        "不分組",
        "なし",
        "없음",
        "Keine",
        "Aucun",
        "Ninguna",
    ),
    "按类型": (
        "By Type",
        "依類型",
        "種類別",
        "유형별",
        "Nach Typ",
        "Par type",
        "Por tipo",
    ),
    "文件名编码": (
        "Filename encoding",
        "檔名編碼",
        "ファイル名エンコーディング",
        "파일 이름 인코딩",
        "Dateinamen-Codierung",
        "Encodage des noms",
        "Codificación de nombres",
    ),
    "显示范围": (
        "Show",
        "顯示範圍",
        "表示範囲",
        "표시 범위",
        "Anzeigebereich",
        "Afficher",
        "Mostrar",
    ),
    "显示列": (
        "Columns",
        "顯示欄位",
        "表示列",
        "표시 열",
        "Spalten",
        "Colonnes",
        "Columnas",
    ),
    "筛选文件名": (
        "Filter filenames",
        "篩選檔名",
        "ファイル名を絞り込む",
        "파일 이름 필터링",
        "Dateinamen filtern",
        "Filtrer les noms",
        "Filtrar nombres",
    ),
    "伪装": (
        "Disguised",
        "偽裝",
        "偽装",
        "위장",
        "Getarnt",
        "Déguisé",
        "Camuflado",
    ),
    "这是一个伪装的 %@ 压缩包": (
        "This is a disguised %@ archive",
        "這是一個偽裝的 %@ 壓縮檔",
        "偽装された %@ アーカイブです",
        "위장된 %@ 압축 파일입니다",
        "Dies ist ein getarntes %@-Archiv",
        "Il s’agit d’une archive %@ déguisée",
        "Es un archivo %@ camuflado",
    ),
    "ParcelZip 可以直接浏览和解压，不需要任何处理。": (
        "ParcelZip can browse and extract it as is; nothing needs fixing.",
        "ParcelZip 可以直接瀏覽和解壓縮，不需要任何處理。",
        "ParcelZip でそのまま閲覧・展開できます。修復は不要です。",
        "ParcelZip에서 그대로 탐색하고 압축을 풀 수 있으며, 별도 처리가 필요 없습니다.",
        "ParcelZip kann es direkt durchsuchen und entpacken – keine Reparatur nötig.",
        "ParcelZip peut la parcourir et l’extraire telle quelle ; aucune réparation n’est nécessaire.",
        "ParcelZip puede explorarlo y extraerlo tal cual; no hace falta repararlo.",
    ),
    "真实格式": (
        "Actual format",
        "實際格式",
        "実際の形式",
        "실제 형식",
        "Tatsächliches Format",
        "Format réel",
        "Formato real",
    ),
    "伪装外壳": (
        "Disguised as",
        "偽裝外殼",
        "偽装ファイル",
        "위장 파일",
        "Getarnt als",
        "Déguisé en",
        "Camuflado como",
    ),
    "文件扩展名": (
        "File extension",
        "副檔名",
        "拡張子",
        "파일 확장자",
        "Dateiendung",
        "Extension",
        "Extensión",
    ),
    "前置数据": (
        "Leading data",
        "前置資料",
        "先頭データ",
        "앞부분 데이터",
        "Vorangestellte Daten",
        "Données en tête",
        "Datos iniciales",
    ),
    "尾部冗余": (
        "Trailing data",
        "尾部冗餘",
        "末尾の余分なデータ",
        "끝부분 잉여 데이터",
        "Überzählige Daten am Ende",
        "Données en fin",
        "Datos sobrantes al final",
    ),
    "要发给没装 ParcelZip 的人？": (
        "Sending it to someone without ParcelZip?",
        "要傳給沒有安裝 ParcelZip 的人？",
        "ParcelZip を使っていない人に送りますか？",
        "ParcelZip이 없는 사람에게 보내나요?",
        "An jemanden ohne ParcelZip senden?",
        "Vous l’envoyez à quelqu’un sans ParcelZip ?",
        "¿Lo vas a enviar a alguien sin ParcelZip?",
    ),
    "另存为标准压缩包…": (
        "Save as Standard Archive…",
        "另存為標準壓縮檔…",
        "標準アーカイブとして保存…",
        "표준 압축 파일로 저장…",
        "Als Standardarchiv speichern…",
        "Enregistrer comme archive standard…",
        "Guardar como archivo estándar…",
    ),
    "资源管理器右键": (
        "Explorer Menu",
        "檔案總管右鍵",
        "エクスプローラーメニュー",
        "탐색기 메뉴",
        "Explorer-Menü",
        "Menu Explorateur",
        "Menú del Explorador",
    ),
    "在资源管理器中显示": (
        "Show in Explorer",
        "在檔案總管中顯示",
        "エクスプローラーで表示",
        "탐색기에서 표시",
        "Im Explorer anzeigen",
        "Afficher dans l'Explorateur",
        "Mostrar en el Explorador",
    ),
    "解压完成后在资源管理器中显示结果": (
        "Show extracted files in Explorer when finished",
        "解壓完成後在檔案總管中顯示結果",
        "展開後にエクスプローラーで結果を表示",
        "압축 해제 후 탐색기에서 결과 표시",
        "Entpackte Dateien danach im Explorer anzeigen",
        "Afficher le résultat dans l'Explorateur après extraction",
        "Mostrar los archivos extraídos en el Explorador al finalizar",
    ),
    "Windows 11 资源管理器右键扩展已启用。": (
        "Windows 11 Explorer context menu extension is enabled.",
        "Windows 11 檔案總管右鍵擴充已啟用。",
        "Windows 11 エクスプローラー拡張メニューは有効です。",
        "Windows 11 탐색기 컨텍스트 메뉴 확장이 활성화되었습니다.",
        "Windows 11 Explorer-Kontextmenü-Erweiterung ist aktiviert.",
        "L'extension du menu contextuel Windows 11 est activée.",
        "La extensión del menú contextual de Windows 11 está activada.",
    ),
    "尚未注册资源管理器右键扩展。": (
        "Explorer context menu extension is not registered yet.",
        "尚未註冊檔案總管右鍵擴充。",
        "エクスプローラー拡張メニューはまだ登録されていません。",
        "탐색기 컨텍스트 메뉴 확장이 아직 등록되지 않았습니다.",
        "Explorer-Kontextmenü-Erweiterung ist noch nicht registriert.",
        "L'extension du menu contextuel n'est pas encore enregistrée.",
        "La extensión del menú contextual aún no está registrada.",
    ),
    "卸载右键菜单": (
        "Remove Context Menu",
        "解除安裝右鍵選單",
        "右クリックメニューを解除",
        "컨텍스트 메뉴 제거",
        "Kontextmenü entfernen",
        "Supprimer le menu contextuel",
        "Quitar menú contextual",
    ),
    "已成功注册 Windows 资源管理器右键菜单。": (
        "Successfully registered Windows Explorer context menu.",
        "已成功註冊 Windows 檔案總管右鍵選單。",
        "Windows エクスプローラーの右クリックメニューを登録しました。",
        "Windows 탐색기 컨텍스트 메뉴가 등록되었습니다.",
        "Windows Explorer-Kontextmenü erfolgreich registriert.",
        "Menu contextuel Windows enregistré avec succès.",
        "Menú contextual de Windows registrado correctamente.",
    ),
    "已移除 Windows 资源管理器右键菜单。": (
        "Removed Windows Explorer context menu.",
        "已移除 Windows 檔案總管右鍵選單。",
        "Windows エクスプローラーの右クリックメニューを削除しました。",
        "Windows 탐색기 컨텍스트 메뉴가 제거되었습니다.",
        "Windows Explorer-Kontextmenü entfernt.",
        "Menu contextuel Windows supprimé.",
        "Menú contextual de Windows eliminado.",
    ),
    "已将 ParcelZip 设为常用压缩格式的默认打开方式。": (
        "Registered ParcelZip as the default handler for common archive formats.",
        "已將 ParcelZip 設為常用壓縮格式的預設開啟方式。",
        "一般的な書庫形式の既定アプリに ParcelZip を登録しました。",
        "일반 압축 형식의 기본 앱으로 ParcelZip을 등록했습니다.",
        "ParcelZip als Standardprogramm für gängige Archivformate registriert.",
        "ParcelZip a été défini comme application par défaut pour les archives courantes.",
        "ParcelZip registrado como aplicación predeterminada para archivos comprimidos.",
    ),
    "已将 ParcelZip 设为全部 %d 种压缩格式的默认打开方式。": (
        "ParcelZip now opens all %d archive formats by default.",
        "已將 ParcelZip 設為全部 %d 種壓縮格式的預設開啟方式。",
        "%d 種類すべての書庫形式を ParcelZip で開くように設定しました。",
        "%d개 압축 형식 모두 ParcelZip으로 열리도록 설정했습니다.",
        "ParcelZip öffnet jetzt alle %d Archivformate standardmäßig.",
        "ParcelZip ouvre désormais les %d formats d’archive par défaut.",
        "ParcelZip abre ahora los %d formatos de archivo comprimido de forma predeterminada.",
    ),
    "已关联 %d/%d 种格式。其余格式已被其他软件设为默认，Windows 只允许在系统设置中更改：已打开 ParcelZip 的「默认应用」页面，把列表中的格式改选为 ParcelZip 即可。": (
        "%d/%d formats associated. Other apps own the rest, and Windows only lets you change that in Settings: ParcelZip’s Default apps page is open — switch the listed formats to ParcelZip there.",
        "已關聯 %d/%d 種格式。其餘格式已被其他軟體設為預設，Windows 只允許在系統設定中變更：已開啟 ParcelZip 的「預設應用程式」頁面，將清單中的格式改選為 ParcelZip 即可。",
        "%d/%d 種類の形式を関連付けました。残りは他のアプリが既定になっており、Windows では設定でのみ変更できます。ParcelZip の「既定のアプリ」ページを開いたので、一覧の形式を ParcelZip に切り替えてください。",
        "%d/%d개 형식을 연결했습니다. 나머지는 다른 앱이 기본값으로 사용 중이며 Windows에서는 설정에서만 바꿀 수 있습니다. ParcelZip의 기본 앱 페이지를 열었으니 목록의 형식을 ParcelZip으로 바꾸세요.",
        "%d/%d Formate verknüpft. Die übrigen gehören anderen Apps, und Windows erlaubt die Änderung nur in den Einstellungen: Die Seite „Standard-Apps“ von ParcelZip ist geöffnet – stellen Sie die aufgeführten Formate dort auf ParcelZip um.",
        "%d/%d formats associés. Les autres appartiennent à d’autres applications et Windows ne permet de les changer que dans Paramètres : la page Applications par défaut de ParcelZip est ouverte, choisissez-y ParcelZip pour les formats listés.",
        "%d/%d formatos asociados. El resto pertenece a otras aplicaciones y Windows solo permite cambiarlo en Configuración: se abrió la página Aplicaciones predeterminadas de ParcelZip; cambia allí los formatos de la lista a ParcelZip.",
    ),
    "当前已关联 %d/%d 种压缩格式": (
        "%d/%d archive formats open with ParcelZip",
        "目前已關聯 %d/%d 種壓縮格式",
        "%d/%d 種類の書庫形式が関連付け済み",
        "%d/%d개 압축 형식 연결됨",
        "%d/%d Archivformate verknüpft",
        "%d/%d formats d’archive associés",
        "%d/%d formatos de archivo asociados",
    ),
    "打开 Windows 默认应用设置": (
        "Open Windows Default Apps",
        "開啟 Windows 預設應用程式設定",
        "Windows の既定のアプリ設定を開く",
        "Windows 기본 앱 설정 열기",
        "Windows-Standard-Apps öffnen",
        "Ouvrir les applications par défaut",
        "Abrir aplicaciones predeterminadas",
    ),
    "按空格键或 Esc 关闭预览": (
        "Press Space or Esc to close",
        "按空白鍵或 Esc 關閉預覽",
        "Space または Esc で閉じる",
        "Space 또는 Esc로 닫기",
        "Leertaste oder Esc zum Schließen",
        "Appuyez sur Espace ou Échap pour fermer",
        "Pulsa Espacio o Esc para cerrar",
    ),
    "使用外部应用打开": (
        "Open with Default App",
        "使用預設應用程式開啟",
        "既定のアプリで開く",
        "기본 앱으로 열기",
        "Mit Standard-App öffnen",
        "Ouvrir avec l'application par défaut",
        "Abrir con la aplicación predeterminada",
    ),
    "找不到内置 7z.exe 引擎：%@": (
        "Bundled 7z.exe engine not found: %@",
        "找不到內建 7z.exe 引擎：%@",
        "内蔵 7z.exe エンジンが見つかりません: %@",
        "내장 7z.exe 엔진을 찾을 수 없습니다: %@",
        "Eingebettete 7z.exe-Engine nicht gefunden: %@",
        "Moteur 7z.exe intégré introuvable : %@",
        "No se encontró el motor 7z.exe integrado: %@",
    ),
    "已通过本地文件头扫描重建 ZIP 中央目录并验证修复结果。": (
        "Rebuilt ZIP Central Directory from local headers and verified the archive.",
        "已透過本地檔案頭掃描重建 ZIP 中央目錄並驗證修復結果。",
        "ローカルヘッダーのスキャンにより ZIP 中央ディレクトリを再構築し検証しました。",
        "로컬 헤더 스캔으로 ZIP 중앙 디렉터리를 재구성하고 검증했습니다.",
        "ZIP-Zentralverzeichnis aus lokalen Headern neu erstellt und verifiziert.",
        "Répertoire central ZIP reconstruit depuis les en-têtes locaux et vérifié.",
        "Directorio central ZIP reconstruido desde cabeceras locales y verificado.",
    ),
    "拖出选中项": (
        "Drag Out Selected",
        "拖出選取項目",
        "選択項目をドラッグ抽出",
        "선택 항목 드래그 추출",
        "Auswahl herausziehen",
        "Glisser la sélection",
        "Arrastrar selección",
    ),
    "复制路径": (
        "Copy Path",
        "複製路徑",
        "パスをコピー",
        "경로 복사",
        "Pfad kopieren",
        "Copier le chemin",
        "Copiar ruta",
    ),
    "标准 40%": (
        "Standard 40%",
        "標準 40%",
        "標準 40%",
        "표준 40%",
        "Standard 40%",
        "Standard 40 %",
        "Estándar 40 %",
    ),
    "半屏 55%": (
        "Half 55%",
        "半螢幕 55%",
        "半画面 55%",
        "반화면 55%",
        "Halb 55%",
        "Moitié 55 %",
        "Mitad 55 %",
    ),
    "沉浸大图 72%": (
        "Large 72%",
        "沉浸大圖 72%",
        "大画面 72%",
        "큰 미리보기 72%",
        "Groß 72%",
        "Grand 72 %",
        "Grande 72 %",
    ),
    "专注看图": (
        "Focus Viewer",
        "專注看圖",
        "画像フォーカス",
        "이미지 집중",
        "Bildfokus",
        "Mode image",
        "Enfoque imagen",
    ),
    "主题模式": (
        "Theme",
        "主題模式",
        "テーマ",
        "테마",
        "Erscheinungsbild",
        "Thème",
        "Tema",
    ),
    "浅色": (
        "Light",
        "淺色",
        "ライト",
        "라이트",
        "Hell",
        "Clair",
        "Claro",
    ),
    "深色": (
        "Dark",
        "深色",
        "ダーク",
        "다크",
        "Dunkel",
        "Sombre",
        "Oscuro",
    ),
    "控制从资源管理器双击压缩包时的默认行为；右键菜单中的「浏览与预览」始终会打开软件界面。": (
        "Controls the default action when double-clicking an archive in File Explorer. “Browse & Preview” in the context menu always opens the app window.",
        "控制從檔案總管雙擊壓縮檔時的預設行為；右鍵選單中的「瀏覽與預覽」始終會開啟軟體介面。",
        "エクスプローラーでアーカイブをダブルクリックしたときの既定動作を設定します。右クリックメニューの「閲覧とプレビュー」は常にウィンドウを開きます。",
        "파일 탐색기에서 압축 파일을 더블 클릭할 때의 기본 동작을 설정합니다. 우클릭 메뉴의 ‘탐색 및 미리보기’는 항상 앱 창을 엽니다.",
        "Legt die Standardaktion beim Doppelklick im Datei-Explorer fest. „Durchsuchen & Vorschau“ im Kontextmenü öffnet immer das Programmfenster.",
        "Définit l’action par défaut au double-clic dans l’Explorateur de fichiers. « Parcourir et prévisualiser » dans le menu contextuel ouvre toujours la fenêtre.",
        "Controla la acción predeterminada al hacer doble clic en el Explorador de archivos. «Explorar y previsualizar» en el menú contextual siempre abre la ventana.",
    ),
    "个文件": (
        "files",
        "個檔案",
        "ファイル",
        "파일",
        "Dateien",
        "fichiers",
        "archivos",
    ),
    "个文件夹": (
        "folders",
        "個資料夾",
        "フォルダ",
        "폴더",
        "Ordner",
        "dossiers",
        "carpetas",
    ),
    "已解压至「%@」": (
        "Extracted to \"%@\"",
        "已解壓至「%@」",
        "「%@」に展開しました",
        "「%@」에 압축 해제됨",
        "Entpackt nach „%@“",
        "Extrait vers « %@ »",
        "Extraído en «%@»",
    ),
    "已解压 %d 项到「%@」": (
        "Extracted %d item(s) to \"%@\"",
        "已解壓 %d 項到「%@」",
        "%d 項目を「%@」に展開しました",
        "%d개 항목을 「%@」에 압축 해제함",
        "%d Element(e) nach „%@“ entpackt",
        "%d élément(s) extrait(s) vers « %@ »",
        "%d elemento(s) extraído(s) en «%@»",
    ),
    "已添加 %d 项到压缩包": (
        "Added %d item(s) to archive",
        "已新增 %d 項到壓縮檔",
        "%d 項目を書庫に追加しました",
        "%d개 항목을 압축 파일에 추가함",
        "%d Element(e) zum Archiv hinzugefügt",
        "%d élément(s) ajouté(s) à l'archive",
        "%d elemento(s) añadido(s) al archivo",
    ),
    "已删除 %d 项": (
        "Deleted %d item(s)",
        "已刪除 %d 項",
        "%d 項目を削除しました",
        "%d개 항목 삭제됨",
        "%d Element(e) gelöscht",
        "%d élément(s) supprimé(s)",
        "%d elemento(s) eliminado(s)",
    ),
    "已重命名为「%@」": (
        "Renamed to \"%@\"",
        "已重新命名為「%@」",
        "「%@」に名前を変更しました",
        "「%@」(으)로 이름 변경됨",
        "Umbenannt in „%@“",
        "Renommé en « %@ »",
        "Renombrado a «%@»",
    ),
    "无效的名称「%@」。": (
        "Invalid name \"%@\".",
        "無效的名稱「%@」。",
        "無効な名前「%@」です。",
        "잘못된 이름 「%@」.",
        "Ungültiger Name „%@“.",
        "Nom invalide « %@ ».",
        "Nombre no válido «%@».",
    ),
    "没有可提取的条目。": (
        "No entries to extract.",
        "沒有可提取的項目。",
        "展開する項目がありません。",
        "추출할 항목이 없습니다.",
        "Keine Einträge zum Entpacken.",
        "Aucun élément à extraire.",
        "No hay elementos para extraer.",
    ),
    "已清理所有临时预览与嵌套缓存。": (
        "Cleared all temporary preview and nested archive caches.",
        "已清理所有暫存預覽與巢狀快取。",
        "一時プレビューと入れ子キャッシュをすべて削除しました。",
        "모든 임시 미리보기 및 중첩 캐시를 정리했습니다.",
        "Alle temporären Vorschau- und verschachtelten Caches gelöscht.",
        "Tous les caches temporaires d'aperçu et d'archives imbriquées ont été vidés.",
        "Se limpiaron todas las cachés temporales de vista previa y anidamiento.",
    ),
    "批量解压结果": (
        "Batch Extraction Results",
        "批次解壓結果",
        "一括展開の結果",
        "일괄 압축 해제 결과",
        "Ergebnisse der Stapel-Entpackung",
        "Résultats de l'extraction par lot",
        "Resultados de extracción por lotes",
    ),
    "完整性校验结果": (
        "Integrity Test Results",
        "完整性校驗結果",
        "整合性テストの結果",
        "무결성 검사 결과",
        "Ergebnisse der Integritätsprüfung",
        "Résultats du test d'intégrité",
        "Resultados de comprobación de integridad",
    ),
    "正在打开「%@」": (
        "Opening \"%@\"",
        "正在開啟「%@」",
        "「%@」を開いています",
        "「%@」 여는 중",
        "„%@“ wird geöffnet",
        "Ouverture de « %@ »",
        "Abriendo «%@»",
    ),
    "正在删除条目": (
        "Deleting entries",
        "正在刪除項目",
        "項目を削除しています",
        "항목 삭제 중",
        "Einträge werden gelöscht",
        "Suppression des éléments",
        "Eliminando elementos",
    ),
    "正在重命名": (
        "Renaming",
        "正在重新命名",
        "名前を変更しています",
        "이름 변경 중",
        "Wird umbenannt",
        "Renommage en cours",
        "Renombrando",
    ),
    "正在进入嵌套压缩包：%@": (
        "Opening nested archive: %@",
        "正在進入巢狀壓縮檔：%@",
        "入れ子書庫を開いています: %@",
        "중첩 압축 파일 여는 중: %@",
        "Verschachteltes Archiv wird geöffnet: %@",
        "Ouverture de l'archive imbriquée : %@",
        "Abriendo archivo anidado: %@",
    ),
    "已截断，仅预览前 512 KB": (
        "Truncated to first 512 KB for preview",
        "已截斷，僅預覽前 512 KB",
        "プレビューのため先頭 512 KB のみ表示",
        "미리보기를 위해 처음 512 KB만 표시됨",
        "Für Vorschau auf die ersten 512 KB gekürzt",
        "Tronqué aux 512 premiers Ko pour l'aperçu",
        "Truncado a los primeros 512 KB para vista previa",
    ),
    "文件": (
        "File",
        "檔案",
        "ファイル",
        "파일",
        "Datei",
        "Fichier",
        "Archivo",
    ),
    "抢救结果": (
        "Salvaged",
        "搶救結果",
        "救出結果",
        "복구 결과",
        "Gerettet",
        "Récupéré",
        "Rescatado",
    ),
    "已取消": (
        "Cancelled",
        "已取消",
        "キャンセル済み",
        "취소됨",
        "Abgebrochen",
        "Annulé",
        "Cancelado",
    ),
    "校验失败": (
        "Verification failed",
        "校驗失敗",
        "検証に失敗しました",
        "검사 실패",
        "Prüfung fehlgeschlagen",
        "Échec de la vérification",
        "Error de verificación",
    ),
    "校验通过（%d 个文件，耗时 %.2f 秒）": (
        "Verified (%d files in %.2fs)",
        "校驗通過（%d 個檔案，耗時 %.2f 秒）",
        "検証成功（%d ファイル、%.2f 秒）",
        "검사 통과 (%d개 파일, %.2f초)",
        "Bestanden (%d Dateien in %.2f s)",
        "Réussi (%d fichiers en %.2f s)",
        "Verificado (%d archivos en %.2f s)",
    ),
    "完整性校验通过（%d 个文件，耗时 %.2f 秒）": (
        "Integrity check passed (%d files in %.2fs)",
        "完整性校驗通過（%d 個檔案，耗時 %.2f 秒）",
        "整合性チェック合格（%d ファイル、%.2f 秒）",
        "무결성 검사 통과 (%d개 파일, %.2f초)",
        "Integritätsprüfung bestanden (%d Dateien in %.2f s)",
        "Contrôle d'intégrité réussi (%d fichiers en %.2f s)",
        "Comprobación de integridad correcta (%d archivos en %.2f s)",
    ),
    "完整性校验发现 %d 项错误": (
        "Integrity check found %d error(s)",
        "完整性校驗發現 %d 項錯誤",
        "整合性チェックで %d 件のエラーを検出",
        "무결성 검사에서 %d개의 오류 발견",
        "Integritätsprüfung fand %d Fehler",
        "Le contrôle d'intégrité a trouvé %d erreur(s)",
        "La comprobación encontró %d error(es)",
    ),
    "ZIP 文件过小，无法重建。": (
        "ZIP file is too small to reconstruct.",
        "ZIP 檔案過小，無法重建。",
        "ZIP ファイルが小さすぎて再構築できません。",
        "ZIP 파일이 너무 작아 재구성할 수 없습니다.",
        "ZIP-Datei ist zu klein für eine Rekonstruktion.",
        "Le fichier ZIP est trop petit pour être reconstruit.",
        "El archivo ZIP es demasiado pequeño para reconstruirlo.",
    ),
    "未在文件中找到任何有效的 ZIP 本地文件头。": (
        "No valid ZIP local file headers found.",
        "未在檔案中找到任何有效的 ZIP 本地檔案頭。",
        "有効な ZIP ローカルヘッダーが見つかりません。",
        "유효한 ZIP 로컬 파일 헤더를 찾을 수 없습니다.",
        "Keine gültigen lokalen ZIP-Header gefunden.",
        "Aucun en-tête local ZIP valide trouvé.",
        "No se encontraron cabeceras locales ZIP válidas.",
    ),
    "未能从损坏的 ZIP 中恢复任何完整文件条目。": (
        "Could not recover any intact entries from the damaged ZIP.",
        "未能從損毀的 ZIP 中恢復任何完整檔案項目。",
        "破損した ZIP から完全な項目を復元できませんでした。",
        "손상된 ZIP에서 완전한 항목을 복구하지 못했습니다.",
        "Aus dem beschädigten ZIP konnten keine intakten Einträge wiederhergestellt werden.",
        "Impossible de récupérer des entrées intactes depuis le ZIP endommagé.",
        "No se pudieron recuperar entradas intactas del ZIP dañado.",
    ),
    "加密": (
        "Encrypted",
        "已加密",
        "暗号化",
        "암호화됨",
        "Verschlüsselt",
        "Chiffré",
        "Cifrado",
    ),
    "Windows 11 现代右键菜单已启用。": (
        "Windows 11 modern context menu is enabled.",
        "Windows 11 現代右鍵選單已啟用。",
        "Windows 11 モダン右クリックメニューは有効です。",
        "Windows 11 모던 컨텍스트 메뉴가 활성화되었습니다.",
        "Modernes Windows 11-Kontextmenü ist aktiviert.",
        "Le menu contextuel moderne Windows 11 est activé.",
        "El menú contextual moderno de Windows 11 está activado.",
    ),
    "已成功注册 Windows 11 现代右键菜单。": (
        "Successfully registered Windows 11 modern context menu.",
        "已成功註冊 Windows 11 現代右鍵選單。",
        "Windows 11 モダン右クリックメニューを登録しました。",
        "Windows 11 모던 컨텍스트 메뉴를 등록했습니다.",
        "Modernes Windows 11-Kontextmenü erfolgreich registriert.",
        "Menu contextuel moderne Windows 11 enregistré avec succès.",
        "Menú contextual moderno de Windows 11 registrado correctamente.",
    ),
    "已启用经典右键菜单（Win11 中可通过「显示更多选项」或 Shift+右键使用）。": (
        "Classic context menu enabled (in Win11, use 'Show more options' or Shift+Right-Click).",
        "已啟用經典右鍵選單（Win11 中可透過「顯示更多選項」或 Shift+右鍵使用）。",
        "クラシック右クリックメニューを有効化しました（Win11 では「その他のオプションを表示」または Shift+右クリックで表示）。",
        "클래식 컨텍스트 메뉴가 활성화되었습니다 (Win11에서는 '더 많은 옵션 표시' 또는 Shift+우클릭 사용).",
        "Klassisches Kontextmenü aktiviert (unter Win11 über „Weitere Optionen anzeigen“ oder Umschalt+Rechtsklick).",
        "Menu contextuel classique activé (sous Win11, utilisez « Afficher plus d'options » ou Maj+Clic droit).",
        "Menú contextual clásico activado (en Win11, usa «Mostrar más opciones» o Shift+Clic derecho).",
    ),
    "已启用经典右键菜单（Win11 中可通过「显示更多选项」或 Shift+右键使用；开启系统「开发者模式」可升级为 Win11 顶层菜单）。": (
        "Classic context menu enabled (use 'Show more options' or Shift+Right-Click in Win11; enable Developer Mode to upgrade to the top-level Win11 menu).",
        "已啟用經典右鍵選單（Win11 中可透過「顯示更多選項」或 Shift+右鍵使用；開啟系統「開發人員模式」可升級為 Win11 頂層選單）。",
        "クラシック右クリックメニューが有効です（Win11 では Shift+右クリック、開発者モードを有効にすると Win11 トップレベルメニューにアップグレードできます）。",
        "클래식 컨텍스트 메뉴가 활성화되었습니다 (Win11에서 Shift+우클릭으로 사용, 개발자 모드를 켜면 Win11 최상위 메뉴로 업그레이드됩니다).",
        "Klassisches Kontextmenü aktiviert (unter Win11 Umschalt+Rechtsklick; Entwicklermodus für Win11-Hauptmenü aktivieren).",
        "Menu contextuel classique activé (Maj+Clic droit sous Win11 ; activez le mode développeur pour le menu principal Win11).",
        "Menú contextual clásico activado (Shift+Clic derecho en Win11; activa el Modo de desarrollador para el menú principal de Win11).",
    ),
    # Windows-only UI strings and previously untranslated messages (v1.3.8)
    "请填写压缩包名称并选择输出位置。": (
        "Enter an archive name and choose an output folder.",
        "請填寫壓縮檔名稱並選擇輸出位置。",
        "アーカイブ名を入力し、出力先フォルダを選択してください。",
        "압축 파일 이름을 입력하고 출력 폴더를 선택하세요.",
        "Archivnamen eingeben und Zielordner wählen.",
        "Saisissez un nom d’archive et choisissez un dossier de sortie.",
        "Introduzca un nombre de archivo y elija una carpeta de salida.",
    ),
    "0 = 不分卷": (
        "0 = no split",
        "0 = 不分卷",
        "0 = 分割しない",
        "0 = 분할 안 함",
        "0 = nicht teilen",
        "0 = pas de fractionnement",
        "0 = sin dividir",
    ),
    "卡片": (
        "Cards",
        "卡片",
        "カード",
        "카드",
        "Karten",
        "Cartes",
        "Tarjetas",
    ),
    "渲染": (
        "Rendered",
        "渲染",
        "表示",
        "렌더링",
        "Gerendert",
        "Rendu",
        "Renderizado",
    ),
    "源码": (
        "Source",
        "原始碼",
        "ソース",
        "소스",
        "Quelltext",
        "Source",
        "Código",
    ),
    "状态": (
        "Status",
        "狀態",
        "状態",
        "상태",
        "Status",
        "État",
        "Estado",
    ),
    "「%@」需要密码。": (
        "“%@” requires a password.",
        "「%@」需要密碼。",
        "「%@」にはパスワードが必要です。",
        "‘%@’에 암호가 필요합니다.",
        "„%@“ erfordert ein Passwort.",
        "« %@ » nécessite un mot de passe.",
        "«%@» requiere una contraseña.",
    ),
    "此文件超过 %@ 的预览大小上限。": (
        "This file exceeds the %@ preview size limit.",
        "此檔案超過 %@ 的預覽大小上限。",
        "このファイルはプレビューの上限サイズ（%@）を超えています。",
        "이 파일은 미리보기 크기 제한(%@)을 초과합니다.",
        "Diese Datei überschreitet die Vorschaugrenze von %@.",
        "Ce fichier dépasse la limite d’aperçu de %@.",
        "Este archivo supera el límite de vista previa de %@.",
    ),
    "文件列表不能包含空路径、引号或换行符。": (
        "The file list cannot contain empty paths, quotes or line breaks.",
        "檔案清單不能包含空路徑、引號或換行符號。",
        "ファイルリストに空のパス、引用符、改行を含めることはできません。",
        "파일 목록에는 빈 경로, 따옴표 또는 줄바꿈을 포함할 수 없습니다.",
        "Die Dateiliste darf keine leeren Pfade, Anführungszeichen oder Zeilenumbrüche enthalten.",
        "La liste de fichiers ne peut pas contenir de chemins vides, de guillemets ni de sauts de ligne.",
        "La lista de archivos no puede contener rutas vacías, comillas ni saltos de línea.",
    ),
    "发布失败，已保留暂存目录以便恢复。\n%@": (
        "Publishing failed; the staging folder was kept so the files can be recovered.\n%@",
        "發布失敗，已保留暫存目錄以便復原。\n%@",
        "公開に失敗しました。復元できるようステージングフォルダを保持しています。\n%@",
        "게시에 실패했습니다. 복구할 수 있도록 임시 폴더를 보존했습니다.\n%@",
        "Veröffentlichen fehlgeschlagen; der Staging-Ordner wurde zur Wiederherstellung behalten.\n%@",
        "Échec de la publication ; le dossier de préparation a été conservé pour permettre la récupération.\n%@",
        "Error al publicar; se conservó la carpeta temporal para poder recuperar los archivos.\n%@",
    ),
    "系统内置播放器暂不支持此媒体格式或编码，请使用默认应用打开。": (
        "The built-in player does not support this media format or codec. Please open it with the default app.",
        "系統內建播放器暫不支援此媒體格式或編碼，請使用預設應用程式開啟。",
        "内蔵プレーヤーはこのメディア形式またはコーデックに対応していません。既定のアプリで開いてください。",
        "내장 플레이어에서 이 미디어 형식 또는 코덱을 지원하지 않습니다. 기본 앱으로 여세요.",
        "Der integrierte Player unterstützt dieses Medienformat oder diesen Codec nicht. Bitte mit der Standard-App öffnen.",
        "Le lecteur intégré ne prend pas en charge ce format ou codec média. Veuillez l’ouvrir avec l’application par défaut.",
        "El reproductor integrado no admite este formato o códec multimedia. Ábrelo con la aplicación predeterminada.",
    ),
    "共 %d 项": (
        "%d items",
        "共 %d 項",
        "%d 項目",
        "%d개 항목",
        "%d Elemente",
        "%d éléments",
        "%d elementos",
    ),
    "该布局仅在经典右键菜单中生效。": (
        "This layout only applies to the classic context menu.",
        "此版面僅在經典右鍵選單中生效。",
        "このレイアウトはクラシックなコンテキストメニューでのみ有効です。",
        "이 레이아웃은 클래식 상황에 맞는 메뉴에서만 적용됩니다.",
        "Dieses Layout gilt nur für das klassische Kontextmenü.",
        "Cette disposition ne s’applique qu’au menu contextuel classique.",
        "Este diseño solo se aplica al menú contextual clásico.",
    ),
    "此文件夹为空": (
        "This folder is empty",
        "此資料夾是空的",
        "このフォルダは空です",
        "이 폴더는 비어 있습니다",
        "Dieser Ordner ist leer",
        "Ce dossier est vide",
        "Esta carpeta está vacía",
    ),
    "没有与「%@」匹配的项目": (
        "No items match “%@”",
        "沒有與「%@」相符的項目",
        "「%@」に一致する項目はありません",
        "“%@”와(과) 일치하는 항목이 없습니다",
        "Keine Objekte entsprechen „%@“",
        "Aucun élément ne correspond à « %@ »",
        "Ningún elemento coincide con «%@»",
    ),
    "压缩包与伪装文件": (
        "Archives & Disguised Files",
        "壓縮檔與偽裝檔案",
        "アーカイブと偽装ファイル",
        "압축 파일 및 위장 파일",
        "Archive & getarnte Dateien",
        "Archives et fichiers déguisés",
        "Archivos comprimidos y camuflados",
    ),
    "常见压缩格式": (
        "Common Archive Formats",
        "常見壓縮格式",
        "一般的なアーカイブ形式",
        "일반 압축 형식",
        "Gängige Archivformate",
        "Formats d’archive courants",
        "Formatos de archivo comunes",
    ),
    "选择文件夹": (
        "Choose Folder",
        "選擇資料夾",
        "フォルダーを選択",
        "폴더 선택",
        "Ordner auswählen",
        "Choisir un dossier",
        "Elegir carpeta",
    ),
    "选择解压目标文件夹": (
        "Choose Extraction Destination",
        "選擇解壓縮目標資料夾",
        "展開先フォルダーを選択",
        "압축 풀 대상 폴더 선택",
        "Zielordner zum Entpacken wählen",
        "Choisir le dossier de destination",
        "Elegir carpeta de destino",
    ),
    "无法初始化 Microsoft Edge WebView2 运行时，ParcelZip 界面无法显示。\n\n%@\n\n是否打开微软官方 WebView2 下载页面？": (
        "Couldn’t initialize the Microsoft Edge WebView2 Runtime, so ParcelZip can’t display its window.\n\n%@\n\nOpen Microsoft’s official WebView2 download page?",
        "無法初始化 Microsoft Edge WebView2 執行階段，ParcelZip 介面無法顯示。\n\n%@\n\n是否開啟微軟官方 WebView2 下載頁面？",
        "Microsoft Edge WebView2 ランタイムを初期化できないため、ParcelZip の画面を表示できません。\n\n%@\n\nMicrosoft 公式の WebView2 ダウンロード ページを開きますか？",
        "Microsoft Edge WebView2 런타임을 초기화할 수 없어 ParcelZip 화면을 표시할 수 없습니다.\n\n%@\n\nMicrosoft 공식 WebView2 다운로드 페이지를 여시겠습니까?",
        "Die Microsoft Edge WebView2 Runtime konnte nicht initialisiert werden, daher kann ParcelZip sein Fenster nicht anzeigen.\n\n%@\n\nOffizielle WebView2-Downloadseite von Microsoft öffnen?",
        "Impossible d’initialiser le runtime Microsoft Edge WebView2 : ParcelZip ne peut pas afficher sa fenêtre.\n\n%@\n\nOuvrir la page de téléchargement officielle WebView2 de Microsoft ?",
        "No se pudo inicializar Microsoft Edge WebView2 Runtime, por lo que ParcelZip no puede mostrar su ventana.\n\n%@\n\n¿Abrir la página oficial de descarga de WebView2 de Microsoft?",
    ),
    "已跳过「%@」": (
        "Skipped “%@”",
        "已略過「%@」",
        "「%@」をスキップしました",
        "“%@” 건너뜀",
        "„%@“ übersprungen",
        "« %@ » ignoré",
        "Se omitió «%@»",
    ),
    "链接文件夹": (
        "linked folder",
        "連結資料夾",
        "リンクされたフォルダー",
        "연결된 폴더",
        "verknüpfter Ordner",
        "dossier lié",
        "carpeta vinculada",
    ),
    "层级过深": (
        "nested too deeply",
        "層級過深",
        "階層が深すぎます",
        "계층이 너무 깊음",
        "zu tief verschachtelt",
        "imbrication trop profonde",
        "anidación demasiado profunda",
    ),
    "无法读取": (
        "unreadable",
        "無法讀取",
        "読み取れません",
        "읽을 수 없음",
        "nicht lesbar",
        "illisible",
        "no se puede leer",
    ),
    "已添加 %d 项到压缩包，跳过 %d 个文件夹（%@：%@）": (
        "Added %d items to the archive; skipped %d folders (%@: %@)",
        "已新增 %d 項到壓縮檔，略過 %d 個資料夾（%@：%@）",
        "%d 項目をアーカイブに追加し、%d 個のフォルダーをスキップしました（%@: %@）",
        "압축 파일에 %d개 항목을 추가하고 폴더 %d개를 건너뛰었습니다(%@: %@)",
        "%d Elemente zum Archiv hinzugefügt, %d Ordner übersprungen (%@: %@)",
        "%d éléments ajoutés à l’archive, %d dossiers ignorés (%@ : %@)",
        "Se añadieron %d elementos al archivo; se omitieron %d carpetas (%@: %@)",
    ),
}

SHELL_MENU_KEYS = [
    ("smart_extract_disguised", "智能解压（隐藏压缩包）"),
    ("open_disguised", "浏览隐藏内容"),
    ("repair_disguised", "移除前置数据并修复…"),
    ("test_disguised", "测试隐藏包完整性"),
    ("smart_extract", "智能解压到此处"),
    ("extract_here", "解压到当前文件夹"),
    ("extract_to_folder", "解压到同名文件夹"),
    ("extract_to_custom", "解压到…"),
    ("open", "用 ParcelZip 打开"),
    ("test_integrity", "测试完整性"),
    ("repair_archive", "修复压缩包"),
    ("compress_zip", "压缩为 .zip"),
    ("compress_7z", "压缩为 .7z"),
    ("compress_store_zip", "无损仅存储打包 (.zip)"),
    ("add_to_archive", "添加到压缩包…"),
    ("more_actions", "更多 ParcelZip 操作"),
]


CJK_RE = re.compile(r"[㐀-鿿豈-﫿]")


def unescape_literal(raw: str) -> str:
    return raw.encode("utf-8").decode("unicode_escape").encode("latin-1").decode("utf-8") if "\\" in raw else raw


def verify_windows_localization(translations: dict[str, tuple[str, str, str, str, str, str, str]]) -> None:
    """Fails the build when C# / WebUI code uses a CJK key that has no 8-language translation."""
    used: dict[str, str] = {}
    for cs in sorted(WIN_ROOT.glob("ParcelZip.*/**/*.cs")):
        if any(part in ("bin", "obj", "Bin") for part in cs.parts):
            continue
        text = cs.read_text(encoding="utf-8")
        for match in re.finditer(r'L10n\.[SF]\(\s*"((?:[^"\\]|\\.)*)"', text):
            used.setdefault(unescape_literal(match.group(1)), cs.name)
    for js in sorted((WIN_ROOT / "ParcelZip.App" / "WebUI").glob("*.js")):
        text = js.read_text(encoding="utf-8")
        for match in re.finditer(r"""\bt\(\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")""", text):
            raw = match.group(1) if match.group(1) is not None else match.group(2)
            used.setdefault(unescape_literal(raw), js.name)
    for html in sorted((WIN_ROOT / "ParcelZip.App" / "WebUI").glob("*.html")):
        text = html.read_text(encoding="utf-8")
        for match in re.finditer(r'data-i18n(?:-title)?="([^"]*)"', text):
            used.setdefault(match.group(1), html.name)
    missing = sorted((k, f) for k, f in used.items() if CJK_RE.search(k) and k not in translations)
    if missing:
        lines = "\n".join(f"  - {f}: {k!r}" for k, f in missing)
        raise SystemExit(f"Windows localization check FAILED: {len(missing)} key(s) without translations:\n{lines}")
    print(f"Verified Windows localization: {len(used)} keys referenced by C# / WebUI, 100% covered across {len(LANGS)} languages.")


def load_macos_translations() -> dict[str, tuple[str, str, str, str, str, str, str]]:
    spec = importlib.util.spec_from_file_location("generate_lproj", ROOT / "shared" / "tools" / "generate-lproj.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    combined = dict(mod.TRANSLATIONS)
    combined.update(WINDOWS_EXTRA_TRANSLATIONS)
    return combined


def generate_localization_json(translations: dict[str, tuple[str, str, str, str, str, str, str]]) -> None:
    L10N_OUT.mkdir(parents=True, exist_ok=True)
    # Build per-language maps
    lang_idx = {"en": 0, "zh-Hant": 1, "ja": 2, "ko": 3, "de": 4, "fr": 5, "es": 6}
    for lang in LANGS:
        table: dict[str, str] = {}
        for zh_key in sorted(translations.keys()):
            if lang == "zh-Hans":
                table[zh_key] = zh_key
            else:
                table[zh_key] = translations[zh_key][lang_idx[lang]]
        out_path = L10N_OUT / f"{lang}.json"
        out_path.write_text(json.dumps(table, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Generated {len(LANGS)} localization JSON catalogs ({len(translations)} keys each) in {L10N_OUT}")


def cpp_escape_wide(s: str) -> str:
    out = []
    for ch in s:
        code = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif 0x20 <= code <= 0x7E:
            out.append(ch)
        else:
            out.append(f"\\u{code:04x}")
    return "".join(out)


def generate_shellext_header(translations: dict[str, tuple[str, str, str, str, str, str, str]]) -> None:
    SHELLEXT_DIR.mkdir(parents=True, exist_ok=True)
    lang_idx = {"en": 0, "zh-Hant": 1, "ja": 2, "ko": 3, "de": 4, "fr": 5, "es": 6}

    lines = [
        "#pragma once",
        "// Auto-generated by windows/scripts/generate-win-assets.py from shared 8-language catalog.",
        "#include <string>",
        "#include <string_view>",
        "",
        "namespace parcelzip::l10n {",
        "",
        "struct MenuStrings {",
    ]
    for field, _ in SHELL_MENU_KEYS:
        lines.append(f"    const wchar_t* {field};")
    lines.append("};")
    lines.append("")

    for lang in LANGS:
        ident = lang.replace("-", "_")
        lines.append(f"inline constexpr MenuStrings kStrings_{ident} = {{")
        for field, zh_key in SHELL_MENU_KEYS:
            val = zh_key if lang == "zh-Hans" else translations[zh_key][lang_idx[lang]]
            lines.append(f'    L"{cpp_escape_wide(val)}",')
        lines.append("};")
        lines.append("")

    lines += [
        "inline const MenuStrings& ForLanguage(std::string_view code) {",
        '    if (code == "zh-Hans") return kStrings_zh_Hans;',
        '    if (code == "zh-Hant") return kStrings_zh_Hant;',
        '    if (code == "ja") return kStrings_ja;',
        '    if (code == "ko") return kStrings_ko;',
        '    if (code == "de") return kStrings_de;',
        '    if (code == "fr") return kStrings_fr;',
        '    if (code == "es") return kStrings_es;',
        "    return kStrings_en;",
        "}",
        "",
        "} // namespace parcelzip::l10n",
        "",
    ]
    header_path = SHELLEXT_DIR / "LocalizedMenuStrings.hpp"
    header_path.write_text("\n".join(lines), encoding="utf-8")
    print(f"Generated C++ ShellExt 8-language header: {header_path}")


def generate_icons() -> None:
    """Install the Windows ICO and package logos from the shared brand kit (shared/assets/brand)."""
    icon_script = ROOT / "shared" / "tools" / "generate-icon.py"
    spec = importlib.util.spec_from_file_location("generate_icon", icon_script)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.install_windows()


def main() -> None:
    translations = load_macos_translations()
    verify_windows_localization(translations)
    generate_localization_json(translations)
    generate_shellext_header(translations)
    if "--l10n-only" not in sys.argv[1:]:
        generate_icons()


if __name__ == "__main__":
    main()
