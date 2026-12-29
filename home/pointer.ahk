#Requires AutoHotkey v2.0
#SingleInstance Force

global pointerMode := false
; 通常移動の速さ。Shift を押す間は MovePointer 内の微速を使う。
global speed := 36
global dragging := false
CoordMode "Mouse", "Screen"
OnExit ReleaseDrag

; キーを離してから Windows 検索を開き、修飾キーの干渉を減らす。
!+Enter:: {
    KeyWait "Enter"
    KeyWait "Alt"
    KeyWait "Shift"
    Send "#s"
}
^[::Send "{Escape}"

; Ctrl+Shift+¥/|（JIS の Backspace 左）で Apex を起動する。
^+SC07D:: {
    KeyWait "SC07D"
    Run 'powershell.exe -NoProfile -File "' A_ScriptDir '\apex.ps1"'
}

; Alt+P でポインターモードを切り替える。開始時は選択中の窓の中央へ移動する。
!p:: {
    global pointerMode
    pointerMode := !pointerMode
    KeyWait "p"
    KeyWait "Alt"
    if !pointerMode
        ReleaseDrag()
    if pointerMode {
        try {
            WinGetPos &winX, &winY, &winW, &winH, "A"
            DllCall("SetCursorPos", "Int", winX + winW // 2, "Int", winY + winH // 2)
        }
    }
    SetTimer MovePointer, pointerMode ? 16 : 0
    ToolTip pointerMode ? "Pointer ON" : "Pointer OFF"
    SetTimer HideTip, -900
}

HideTip() {
    ToolTip()
}

ReleaseDrag(*) {
    global dragging
    if dragging {
        Click "Up"
        dragging := false
    }
}

SpaceClickOrDrag() {
    ; 短押しはクリック、長押しはボタンを保持してドラッグする。
    global dragging
    if KeyWait("Space", "T0.25") {
        Click()
    } else {
        Click "Down"
        dragging := true
        KeyWait "Space"
        ReleaseDrag()
    }
}

CloseWindowUnderPointer() {
    ; ポインター下のウィンドウに通常の終了要求を送る。
    ReleaseDrag()
    MouseGetPos , , &hwnd
    if hwnd {
        root := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr")
        if root
            WinClose "ahk_id " root
    }
}

ConfirmAndExit() {
    ; 左クリックしてモードを終了し、すぐ文字入力に戻れるようにする。
    global pointerMode
    KeyWait "i"
    ReleaseDrag()
    pointerMode := false
    SetTimer MovePointer, 0
    HideTip()
    Click()
}

MovePointer() {
    global speed
    ; Shift は細かい位置合わせ用。画面全体の座標で移動する。
    step := GetKeyState("Shift", "P") ? 8 : speed
    x := (GetKeyState("l", "P") ? step : 0) - (GetKeyState("h", "P") ? step : 0)
    y := (GetKeyState("j", "P") ? step : 0) - (GetKeyState("k", "P") ? step : 0)
    if x || y {
        MouseGetPos &mouseX, &mouseY
        DllCall("SetCursorPos", "Int", mouseX + x, "Int", mouseY + y)
    }
}

#HotIf pointerMode
; 以下のキーはポインターモード中だけ有効。
Escape:: {
    global pointerMode := false
    SetTimer MovePointer, 0
    ReleaseDrag()
    HideTip()
}
*h::return
*j::return
*k::return
*l::return
Enter::Click()
+Enter::Click("Right")
Space::SpaceClickOrDrag()
q::CloseWindowUnderPointer()
i::ConfirmAndExit()
u::Click("WheelUp")
d::Click("WheelDown")
Left::Click("WheelLeft")
Right::Click("WheelRight")
#HotIf
