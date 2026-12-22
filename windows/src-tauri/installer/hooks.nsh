; What the installer adds to Tauri's own: RawBoy Desktop in Explorer's "Open with" for photos, in Settings > Default apps, and
; for rawboy-desktop:// links. All of it for the current user, all of it taken away again.
;
; Not `bundle.fileAssociations`: that makes an app the default for its types. As on the Mac, RawBoy is only offered.

!define PHOTO "RawBoy.Photo"
!define APP_COMMAND '"$INSTDIR\${MAINBINARYNAME}.exe"'
!define CAPABILITIES "${MANUPRODUCTKEY}\Capabilities"
!define LINK_KEY "Software\Classes\rawboy-desktop"

; The types the page opens (PHOTO_ACCEPT in web/src/ui/common/files.ts; desktop.test.ts compares them), but for HEIC, which
; WebView2 can't decode.
!macro FOR_EACH_TYPE DO
  !insertmacro ${DO} "dng"
  !insertmacro ${DO} "cr2"
  !insertmacro ${DO} "cr3"
  !insertmacro ${DO} "crw"
  !insertmacro ${DO} "nef"
  !insertmacro ${DO} "nrw"
  !insertmacro ${DO} "arw"
  !insertmacro ${DO} "srf"
  !insertmacro ${DO} "sr2"
  !insertmacro ${DO} "raf"
  !insertmacro ${DO} "rw2"
  !insertmacro ${DO} "orf"
  !insertmacro ${DO} "pef"
  !insertmacro ${DO} "srw"
  !insertmacro ${DO} "x3f"
  !insertmacro ${DO} "3fr"
  !insertmacro ${DO} "fff"
  !insertmacro ${DO} "iiq"
  !insertmacro ${DO} "mos"
  !insertmacro ${DO} "mrw"
  !insertmacro ${DO} "erf"
  !insertmacro ${DO} "kdc"
  !insertmacro ${DO} "dcr"
  !insertmacro ${DO} "rwl"
  !insertmacro ${DO} "raw"
  !insertmacro ${DO} "jpg"
  !insertmacro ${DO} "jpeg"
  !insertmacro ${DO} "png"
  !insertmacro ${DO} "tif"
  !insertmacro ${DO} "tiff"
!macroend

!macro OFFER_FOR EXT
  WriteRegStr SHCTX "Software\Classes\.${EXT}\OpenWithProgids" "${PHOTO}" ""
  WriteRegStr SHCTX "${CAPABILITIES}\FileAssociations" ".${EXT}" "${PHOTO}"
!macroend

!macro WITHDRAW_FOR EXT
  DeleteRegValue SHCTX "Software\Classes\.${EXT}\OpenWithProgids" "${PHOTO}"
  DeleteRegKey /ifempty SHCTX "Software\Classes\.${EXT}\OpenWithProgids"
  DeleteRegKey /ifempty SHCTX "Software\Classes\.${EXT}"
!macroend

; Explorer reads the associations again.
!macro ASSOCIATIONS_CHANGED
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0, p 0, p 0)'
!macroend

!macro NSIS_HOOK_POSTINSTALL
  WriteRegStr SHCTX "Software\Classes\${PHOTO}" "" "Photo"
  WriteRegStr SHCTX "Software\Classes\${PHOTO}\DefaultIcon" "" '${APP_COMMAND},0'
  WriteRegStr SHCTX "Software\Classes\${PHOTO}\Application" "ApplicationName" "${PRODUCTNAME}"
  WriteRegStr SHCTX "Software\Classes\${PHOTO}\shell\open\command" "" '${APP_COMMAND} "%1"'

  WriteRegStr SHCTX "${CAPABILITIES}" "ApplicationName" "${PRODUCTNAME}"
  WriteRegStr SHCTX "${CAPABILITIES}" "ApplicationDescription" "Develops raw photos"
  WriteRegStr SHCTX "Software\RegisteredApplications" "${PRODUCTNAME}" "${CAPABILITIES}"
  !insertmacro FOR_EACH_TYPE OFFER_FOR

  ; "--link" tells a link from a path (openRequest.ts reads it).
  WriteRegStr SHCTX "${LINK_KEY}" "" "URL:${PRODUCTNAME}"
  WriteRegStr SHCTX "${LINK_KEY}" "URL Protocol" ""
  WriteRegStr SHCTX "${LINK_KEY}\DefaultIcon" "" '${APP_COMMAND},0'
  WriteRegStr SHCTX "${LINK_KEY}\shell\open\command" "" '${APP_COMMAND} --link "%1"'
  !insertmacro ASSOCIATIONS_CHANGED
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  !insertmacro FOR_EACH_TYPE WITHDRAW_FOR
  DeleteRegKey SHCTX "Software\Classes\${PHOTO}"
  DeleteRegValue SHCTX "Software\RegisteredApplications" "${PRODUCTNAME}"
  DeleteRegKey SHCTX "${CAPABILITIES}"
  DeleteRegKey SHCTX "${LINK_KEY}"
  !insertmacro ASSOCIATIONS_CHANGED
!macroend
