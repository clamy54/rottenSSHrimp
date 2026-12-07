unit uRdpControl;

{$mode objfpc}{$H+}
{$IFDEF LCLCocoa}{$modeswitch objectivec1}{$ENDIF}

// Rien de FreeRDP ici: la session doit pouvoir demenager en worker.

interface

uses
  Classes, SysUtils, Controls, Graphics, GraphType, LCLType, LCLIntf,
  LMessages, ExtCtrls, uRemoteSurface;

type
  TRdpMouseEvent = procedure(AFlags: Integer; AX, AY: Integer) of object;
  // True = parti vers le serveur
  TRdpKeyEvent = function(AFlags: Integer; ACode: Integer): Boolean of object;
  TRdpSizeEvent = procedure(AWidth, AHeight: Integer) of object;

  TRottenRdpControl = class(TCustomControl)
  private
    FSurface: TRemoteSurface;
    FBitmap: TBitmap;
    FBitmapGen: Int64;
    FTimer: TTimer;
    FDirtyPending: Boolean;

    FOnMouse: TRdpMouseEvent;
    FOnExtMouse: TRdpMouseEvent;
    FOnKey: TRdpKeyEvent;
    FOnEscapeCapture: TNotifyEvent;
    FOnSyncLocks: TNotifyEvent;
    {$IF defined(LCLGtk2) or defined(LCLGtk3) or defined(LCLCocoa)}
    FHwKeycode: Integer;   // vide = -1, PAS 0: 0 est un keycode Cocoa reel
    {$ENDIF}
    {$IFDEF LCLCocoa}
    // Cote retenu a l'ENFONCEMENT: au relachement le bit est deja retombe.
    FModRight: array[0..4] of Boolean;
    {$ENDIF}
    {$IFDEF LCLWin32}
    FXHeld: set of TMouseButton;
    {$ENDIF}
    // Ce que le serveur croit enfonce, index scancode + 256 si etendu. Un
    // relachement perdu, la session Windows le garde jusqu'au reboot,
    // deconnexions comprises.
    FKeysDown: array[0..511] of Boolean;
    // Deux emplacements de Screen.Cursors en alternance: celui qu'on remplace
    // n'est jamais celui sous la souris.
    FCursorSlots: array[0..1] of Integer;
    FCursorFlip: Integer;
    FScale: Integer;   // pixels distants par point: 2 sur Retina en mode net

    procedure RefreshTick(Sender: TObject);
    procedure SyncBitmap;
    procedure RecomputeLayout;
    function ToRemote(AX, AY: Integer; out ARX, ARY: Integer): Boolean;
    procedure SendButton(AButton: TMouseButton; ADown: Boolean;
      AX, AY: Integer);
    function ResolveScancode(AKey: Word; out ASc: Integer;
      out AExt: Boolean): Boolean;
    procedure SendScan(AFlags, ACode: Integer);
    {$IFDEF LCLWin32}
    procedure DropStaleModifiers;
    {$ENDIF}
    procedure WMKillFocus(var Message: TLMKillFocus); message LM_KILLFOCUS;
  protected
    procedure Paint; override;
    procedure Resize; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState;
      X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState;
      X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    function DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint): Boolean; override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
    procedure KeyUp(var Key: Word; Shift: TShiftState); override;
    procedure DoEnter; override;
    procedure DoExit; override;
    procedure WMGetDlgCode(var Message: TLMNoParams); message LM_GETDLGCODE;
    {$IFDEF LCLWin32}
    procedure WndProc(var TheMessage: TLMessage); override;
    {$ENDIF}
    {$IF defined(LCLGtk2) or defined(LCLGtk3) or defined(LCLCocoa)}
    // KeyDown ne voit que la virtuelle; ceux-ci arrivent avant, avec la position.
    procedure CaptureKeycode(AVk: Word; AKeyData: PtrInt; ADown: Boolean);
    procedure CNKeyDown(var Message: TLMKeyDown); message CN_KEYDOWN;
    procedure CNSysKeyDown(var Message: TLMKeyDown); message CN_SYSKEYDOWN;
    procedure CNKeyUp(var Message: TLMKeyUp); message CN_KEYUP;
    procedure CNSysKeyUp(var Message: TLMKeyUp); message CN_SYSKEYUP;
    {$ENDIF}
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    procedure AttachSurface(ASurface: TRemoteSurface);
    procedure NotifyPainted;
    function Snapshot: TBitmap;
    procedure SetRemoteCursor(const ACursor: TRemoteCursor);
    procedure ResetRemoteCursor;
    procedure SetScale(AValue: Integer);
    property Scale: Integer read FScale;

    property OnMouseEvent: TRdpMouseEvent read FOnMouse write FOnMouse;
    property OnExtMouseEvent: TRdpMouseEvent read FOnExtMouse write FOnExtMouse;
    property OnKeyEvent: TRdpKeyEvent read FOnKey write FOnKey;
    property OnEscapeCapture: TNotifyEvent read FOnEscapeCapture
      write FOnEscapeCapture;
    property OnSyncLocks: TNotifyEvent read FOnSyncLocks write FOnSyncLocks;
    // KBD_SYNC_* selon l'etat des verrous du clavier local
    function LockFlags: Cardinal;
    // Relache ce qui est parti enfonce: focus perdu, appli quittee, fermeture.
    procedure ReleaseKeys;
    // Relache tous les modificateurs sans savoir: une session reprise peut
    // en avoir garde un d'une connexion precedente.
    procedure ResetModifiers;
  end;

// Pixels physiques par point de l'ecran qui porte AControl (1 hors Retina).
function HostPixelScale(AControl: TWinControl): Integer;

implementation

uses
  Math, Forms, IntfGraphics, uFreeRdpApi, uRdpScancodes, uTheme
  {$IFDEF LCLCocoa}, uMacKbdLayout, CocoaAll, Cocoa_Extra, CocoaCursor{$ENDIF}
  {$IFDEF LCLGtk2}, x, xlib, xkblib{$ENDIF}
  {$IFDEF LCLGtk3}, LazGtk3, LazGdk3{$ENDIF};

{$IFDEF LCLGtk2}
var
  XLockDisp: PDisplay = nil;
  XLockDispTried: Boolean = False;

// GetKeyState GTK2 ne voit que les touches VUES par l'appli; XKB lit le voyant.
// Pas de X (Wayland pur): repli sur GetKeyState.
function X11LockOn(const AName: string; AVk: Integer): Boolean;
var
  ndx: SmallInt;
  st: Boolean;
begin
  if not XLockDispTried then
  begin
    XLockDispTried := True;
    XLockDisp := XOpenDisplay(nil);
  end;
  st := False;
  if (XLockDisp <> nil) and
     XkbGetNamedIndicator(XLockDisp, XInternAtom(XLockDisp, PChar(AName), 0),
       @ndx, @st, nil, nil) then
    Exit(st);
  Result := (GetKeyState(AVk) and 1) <> 0;
end;
{$ENDIF}

const
  REFRESH_MS = 33;
  CURSOR_SLOT_BASE = 7000;

var
  GNextCursorSlot: Integer = CURSOR_SLOT_BASE;

{$IFDEF LCLCocoa}
// Le detour par TCursorImage perd l'alpha et retourne le masque par groupes de
// huit pixels: une fleche rognee posee sur un pave noir. NSCursor direct.
function CursorFromShape(const C: TRemoteCursor; AScale: Integer): HCURSOR;
var
  rep: NSBitmapImageRep;
  img: NSImage;
  cur: NSCursor;
  dst: PByte;
  px: LongWord;
  i: Integer;
begin
  Result := 0;
  if (C.Width <= 0) or (C.Height <= 0) or
     (Length(C.Pixels) < C.Width * C.Height) then
    Exit;
  rep := NSBitmapImageRep(NSBitmapImageRep.alloc.initWithBitmapDataPlanes_pixelsWide_pixelsHigh__colorSpaceName_bitmapFormat_bytesPerRow_bitsPerPixel(
    nil, C.Width, C.Height, 8, 4, True, False, NSDeviceRGBColorSpace,
    NSAlphaNonpremultipliedBitmapFormat, C.Width * 4, 32));
  if rep = nil then
    Exit;
  dst := PByte(rep.bitmapData);
  for i := 0 to C.Width * C.Height - 1 do
  begin
    px := C.Pixels[i];
    dst[0] := (px shr 16) and $FF;
    dst[1] := (px shr 8) and $FF;
    dst[2] := px and $FF;
    dst[3] := px shr 24;
    Inc(dst, 4);
  end;
  // taille en points: un curseur envoye a 200 % reprend sa taille a l'ecran
  img := NSImage.alloc.initWithSize(NSMakeSize(C.Width / AScale, C.Height / AScale));
  img.addRepresentation(rep);
  rep.release;
  cur := NSCursor.alloc.initWithImage_hotSpot(img,
    NSMakePoint(C.HotX / AScale, C.HotY / AScale));
  img.release;
  if cur <> nil then
    Result := HCURSOR(TCocoaCursor.CreateFromCustomCursor(cur));
end;

function HostPixelScale(AControl: TWinControl): Integer;
var
  f: TCustomForm;
  win: NSWindow;
  s: Double;
begin
  s := 0;
  f := nil;
  if AControl <> nil then
    f := GetParentForm(AControl);
  if f = nil then
    f := Application.MainForm;
  if (f <> nil) and f.HandleAllocated then
  begin
    win := NSView(f.Handle).window;
    if win <> nil then
      s := win.backingScaleFactor;
  end;
  if (s <= 0) and (NSScreen.mainScreen <> nil) then
    s := NSScreen.mainScreen.backingScaleFactor;
  Result := Max(1, Round(s));
end;
{$ELSE}
function HostPixelScale(AControl: TWinControl): Integer;
begin
  Result := 1;
end;

function CursorFromShape(const C: TRemoteCursor; AScale: Integer): HCURSOR;
var
  img: TLazIntfImage;
  bmp: TBitmap;
  ci: TCursorImage;
  desc: TRawImageDescription;
  x, y: Integer;
begin
  Result := 0;
  if (C.Width <= 0) or (C.Height <= 0) or
     (Length(C.Pixels) < C.Width * C.Height) then
    Exit;
  img := TLazIntfImage.Create(0, 0);
  bmp := TBitmap.Create;
  ci := TCursorImage.Create;
  try
    desc.Init_BPP32_B8G8R8A8_M1_BIO_TTB(C.Width, C.Height);
    img.DataDescription := desc;
    for y := 0 to C.Height - 1 do
    begin
      Move(C.Pixels[y * C.Width], img.GetDataLineStart(y)^, C.Width * 4);
      for x := 0 to C.Width - 1 do
        img.Masked[x, y] := (C.Pixels[y * C.Width + x] shr 24) = 0;
    end;
    bmp.LoadFromIntfImage(img);
    ci.Assign(bmp);
    ci.HotSpot := Point(C.HotX, C.HotY);
    Result := ci.ReleaseHandle;
  finally
    ci.Free;
    bmp.Free;
    img.Free;
  end;
end;
{$ENDIF}

constructor TRottenRdpControl.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FScale := 1;
  ControlStyle := ControlStyle + [csOpaque];
  // un relachement hors du controle doit encore nous parvenir
  CaptureMouseButtons := [mbLeft, mbRight, mbMiddle, mbExtra1, mbExtra2];
  TabStop := True;
  Color := clBlack;
  {$IF defined(LCLGtk2) or defined(LCLGtk3) or defined(LCLCocoa)}
  FHwKeycode := -1;
  {$ENDIF}
  FBitmap := TBitmap.Create;
  FBitmap.PixelFormat := pf32bit;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := REFRESH_MS;
  FTimer.OnTimer := @RefreshTick;
  FTimer.Enabled := True;
end;

destructor TRottenRdpControl.Destroy;
var
  i: Integer;
begin
  FTimer.Enabled := False;
  FBitmap.Free;
  if Screen <> nil then
    for i := 0 to High(FCursorSlots) do
      if FCursorSlots[i] <> 0 then
        Screen.Cursors[FCursorSlots[i]] := 0;
  inherited Destroy;
end;

procedure TRottenRdpControl.SetRemoteCursor(const ACursor: TRemoteCursor);
var
  h: HCURSOR;
  slot: Integer;
begin
  case ACursor.Kind of
    rckHidden:
      Cursor := crNone;
    rckShape:
      begin
        h := CursorFromShape(ACursor, FScale);
        if h = 0 then
        begin
          Cursor := crDefault;
          Exit;
        end;
        if FCursorSlots[0] = 0 then
        begin
          FCursorSlots[0] := GNextCursorSlot;
          FCursorSlots[1] := GNextCursorSlot + 1;
          Inc(GNextCursorSlot, 2);
        end;
        FCursorFlip := FCursorFlip xor 1;
        slot := FCursorSlots[FCursorFlip];
        Screen.Cursors[slot] := h;   // detruit l'avant-dernier, pas l'actuel
        Cursor := slot;
      end;
  else
    Cursor := crDefault;
  end;
end;

procedure TRottenRdpControl.ResetRemoteCursor;
begin
  Cursor := crDefault;
end;

procedure TRottenRdpControl.SetScale(AValue: Integer);
begin
  if AValue < 1 then
    AValue := 1;
  if AValue = FScale then
    Exit;
  FScale := AValue;
  RecomputeLayout;
  Invalidate;
end;

procedure TRottenRdpControl.AttachSurface(ASurface: TRemoteSurface);
begin
  FSurface := ASurface;
  FBitmapGen := -1;
  RecomputeLayout;
  Invalidate;
end;

procedure TRottenRdpControl.NotifyPainted;
begin
  FDirtyPending := True;   // le timer peint: un flux rapide noierait l'UI
end;

function TRottenRdpControl.Snapshot: TBitmap;
begin
  Result := nil;
  if FSurface = nil then
    Exit;
  SyncBitmap;
  if (FBitmap.Width <= 0) or (FBitmap.Height <= 0) then
    Exit;
  Result := TBitmap.Create;
  Result.Assign(FBitmap);
end;

procedure TRottenRdpControl.RefreshTick(Sender: TObject);
begin
  if not FDirtyPending then
    Exit;
  FDirtyPending := False;
  SyncBitmap;
  Invalidate;
end;

procedure TRottenRdpControl.SyncBitmap;
var
  w, h: Integer;
  raw: TRawImage;
  r: TRemoteRect;
begin
  if FSurface = nil then
    Exit;
  FSurface.Lock;
  try
    w := FSurface.Width;
    h := FSurface.Height;
    if (w <= 0) or (h <= 0) or (FSurface.Data = nil) then
      Exit;
    FSurface.TakeDirty(r);

    // Pas GetLineStart (= ecran noir), et sans alpha: le 4e octet ment.
    raw.Init;
    raw.Description.Init_BPP32_B8G8R8_BIO_TTB(w, h);
    raw.DataSize := PtrUInt(w) * PtrUInt(h) * REMOTE_BYTES_PER_PIXEL;
    raw.Data := FSurface.Data;
    FBitmap.LoadFromRawImage(raw, False);
    FBitmapGen := FSurface.Generation;
  finally
    FSurface.Unlock;
  end;
  RecomputeLayout;
end;

procedure TRottenRdpControl.RecomputeLayout;
begin
  if (FBitmap.Width > 0) and (FBitmap.Height > 0) then
    if (Width <> FBitmap.Width div FScale) or (Height <> FBitmap.Height div FScale) then
      SetBounds(Left, Top, FBitmap.Width div FScale, FBitmap.Height div FScale);
end;

procedure TRottenRdpControl.Paint;
begin
  if (FSurface = nil) or (FBitmap.Width <= 0) or (FBitmap.Height <= 0) then
  begin
    Canvas.Brush.Color := clBlack;
    Canvas.FillRect(ClientRect);
    Exit;
  end;
  if FScale = 1 then
    Canvas.Draw(0, 0, FBitmap)
  else
    // un pixel distant par pixel physique: rien a interpoler, donc rien de flou
    Canvas.StretchDraw(Rect(0, 0, FBitmap.Width div FScale,
      FBitmap.Height div FScale), FBitmap);
  if Focused then
  begin
    Canvas.Brush.Style := bsClear;
    Canvas.Pen.Color := clBlack;
    Canvas.Pen.Width := 2;
    Canvas.Rectangle(1, 1, Width - 1, Height - 1);
    Canvas.Pen.Width := 1;
    Canvas.Brush.Style := bsSolid;
  end;
end;

procedure TRottenRdpControl.DoEnter;
begin
  inherited DoEnter;
  Invalidate;
  if Assigned(FOnSyncLocks) then
    FOnSyncLocks(Self);
end;

function TRottenRdpControl.LockFlags: Cardinal;
{$IFDEF LCLGtk3}
var
  km: PGdkKeymap;
{$ENDIF}
begin
  Result := 0;
  {$IF defined(DARWIN)}
  // Un clavier Mac n'a pas de NumLock: son pave donne toujours des chiffres
  Result := Result or KBD_SYNC_NUM_LOCK;
  {$ELSEIF defined(LCLGtk2)}
  if X11LockOn('Num Lock', VK_NUMLOCK) then
    Result := Result or KBD_SYNC_NUM_LOCK;
  if X11LockOn('Scroll Lock', VK_SCROLL) then
    Result := Result or KBD_SYNC_SCROLL_LOCK;
  {$ELSEIF defined(LCLGtk3)}
  km := gdk_keymap_get_for_display(gdk_display_get_default);
  if gdk_keymap_get_num_lock_state(km) then
    Result := Result or KBD_SYNC_NUM_LOCK;
  if gdk_keymap_get_scroll_lock_state(km) then
    Result := Result or KBD_SYNC_SCROLL_LOCK;
  if gdk_keymap_get_caps_lock_state(km) then
    Result := Result or KBD_SYNC_CAPS_LOCK;
  Exit;
  {$ELSE}
  if (GetKeyState(VK_NUMLOCK) and 1) <> 0 then
    Result := Result or KBD_SYNC_NUM_LOCK;
  if (GetKeyState(VK_SCROLL) and 1) <> 0 then
    Result := Result or KBD_SYNC_SCROLL_LOCK;
  {$ENDIF}
  {$IFDEF LCLGtk2}
  if X11LockOn('Caps Lock', VK_CAPITAL) then
  {$ELSE}
  if (GetKeyState(VK_CAPITAL) and 1) <> 0 then
  {$ENDIF}
    Result := Result or KBD_SYNC_CAPS_LOCK;
end;

procedure TRottenRdpControl.DoExit;
begin
  inherited DoExit;
  ReleaseKeys;
  Invalidate;
end;

// Alt+Tab, Win+Maj+S, un dialogue: le focus part sans DoExit et le
// relachement arrive chez quelqu'un d'autre.
procedure TRottenRdpControl.WMKillFocus(var Message: TLMKillFocus);
begin
  inherited;
  ReleaseKeys;
end;

const
  // Maj, Ctrl, Alt, Win, gauche puis droite, a l'index de FKeysDown
  MOD_KEYS: array[0..7] of Integer = ($2A, $36, $1D, $11D, $38, $138, $15B, $15C);

// Seul ce qui est parti compte: un relachement perdu en pleine reconnexion
// reste du, ReleaseKeys le renverra.
procedure TRottenRdpControl.SendScan(AFlags, ACode: Integer);
var
  idx: Integer;
begin
  if not Assigned(FOnKey) then
    Exit;
  idx := ACode and $FF;
  if (AFlags and KBD_FLAGS_EXTENDED) <> 0 then
    Inc(idx, $100);
  if FOnKey(AFlags, ACode) then
    FKeysDown[idx] := (AFlags and KBD_FLAGS_RELEASE) = 0;
end;

procedure TRottenRdpControl.ReleaseKeys;
var
  i: Integer;
begin
  for i := 0 to High(FKeysDown) do
    if FKeysDown[i] then
      SendScan(KBD_FLAGS_RELEASE or (Ord(i > $FF) * KBD_FLAGS_EXTENDED),
        i and $FF);
end;

procedure TRottenRdpControl.ResetModifiers;
var
  i: Integer;
begin
  for i := 0 to High(MOD_KEYS) do
    SendScan(KBD_FLAGS_RELEASE or (Ord(MOD_KEYS[i] > $FF) * KBD_FLAGS_EXTENDED),
      MOD_KEYS[i] and $FF);
end;

{$IFDEF LCLWin32}
// Un modificateur relache pendant que le shell avait la main n'a jamais
// prevenu personne. GetKeyState dit l'etat au moment de CE message.
procedure TRottenRdpControl.DropStaleModifiers;
const
  VKS: array[0..7] of Integer = (VK_SHIFT, VK_SHIFT, VK_CONTROL, VK_CONTROL,
    VK_MENU, VK_MENU, VK_LWIN, VK_RWIN);
var
  i: Integer;
begin
  for i := 0 to High(MOD_KEYS) do
    if FKeysDown[MOD_KEYS[i]] and (GetKeyState(VKS[i]) >= 0) then
      SendScan(KBD_FLAGS_RELEASE or (Ord(MOD_KEYS[i] > $FF) * KBD_FLAGS_EXTENDED),
        MOD_KEYS[i] and $FF);
end;
{$ENDIF}

procedure TRottenRdpControl.Resize;
begin
  inherited Resize;
  Invalidate;
end;

function TRottenRdpControl.ToRemote(AX, AY: Integer;
  out ARX, ARY: Integer): Boolean;
begin
  ARX := AX * FScale;
  ARY := AY * FScale;
  Result := (FBitmap.Width > 0) and (ARX >= 0) and (ARY >= 0) and
    (ARX < FBitmap.Width) and (ARY < FBitmap.Height);
end;

procedure TRottenRdpControl.SendButton(AButton: TMouseButton; ADown: Boolean;
  AX, AY: Integer);
var
  rx, ry, flags: Integer;
  ext: Boolean;
begin
  if not ToRemote(AX, AY, rx, ry) then
  begin
    // relachement hors image: le perdre laisse le bouton enfonce la-bas
    if ADown or (FBitmap.Width <= 0) then
      Exit;
    rx := EnsureRange(AX * FScale, 0, FBitmap.Width - 1);
    ry := EnsureRange(AY * FScale, 0, FBitmap.Height - 1);
  end;
  flags := 0;
  ext := False;
  case AButton of
    mbLeft: flags := PTR_FLAGS_BUTTON1;
    mbRight: flags := PTR_FLAGS_BUTTON2;
    mbMiddle: flags := PTR_FLAGS_BUTTON3;
    mbExtra1:
      begin
        flags := PTR_XFLAGS_BUTTON1;
        ext := True;
      end;
    mbExtra2:
      begin
        flags := PTR_XFLAGS_BUTTON2;
        ext := True;
      end;
  else
    Exit;
  end;
  if ext then
  begin
    if ADown then
      flags := flags or PTR_XFLAGS_DOWN;
    if Assigned(FOnExtMouse) then
      FOnExtMouse(flags, rx, ry);
  end
  else
  begin
    if ADown then
      flags := flags or PTR_FLAGS_DOWN;
    if Assigned(FOnMouse) then
      FOnMouse(flags, rx, ry);
  end;
end;

procedure TRottenRdpControl.MouseDown(Button: TMouseButton; Shift: TShiftState;
  X, Y: Integer);
begin
  inherited MouseDown(Button, Shift, X, Y);
  if CanFocus and (not Focused) then
    SetFocus;
  SendButton(Button, True, X, Y);
end;

procedure TRottenRdpControl.MouseUp(Button: TMouseButton; Shift: TShiftState;
  X, Y: Integer);
begin
  inherited MouseUp(Button, Shift, X, Y);
  SendButton(Button, False, X, Y);
end;

{$IFDEF LCLWin32}
// La LCL deduit le bouton X des boutons ENCORE enfonces. Au relachement il n'y
// est plus: l'evenement part a la trappe et le serveur garde le bouton appuye,
// avec la session qui va avec. Le vrai bouton est dans le mot haut de wParam.
procedure TRottenRdpControl.WndProc(var TheMessage: TLMessage);
var
  btn: TMouseButton;
  down: Boolean;
begin
  case TheMessage.Msg of
    LM_XBUTTONDOWN, LM_XBUTTONDBLCLK, LM_XBUTTONTRIPLECLK, LM_XBUTTONQUADCLK,
    LM_XBUTTONUP:
      begin
        case (TheMessage.WParam shr 16) and $FFFF of
          1: btn := mbExtra1;
          2: btn := mbExtra2;
        else
          inherited WndProc(TheMessage);
          Exit;
        end;
        down := TheMessage.Msg <> LM_XBUTTONUP;
        if down then
        begin
          if CanFocus and (not Focused) then
            SetFocus;
          Include(FXHeld, btn);
          MouseCapture := True;
        end
        else
        begin
          Exclude(FXHeld, btn);
          if (FXHeld = []) and (GetKeyState(VK_LBUTTON) >= 0) and
             (GetKeyState(VK_RBUTTON) >= 0) and
             (GetKeyState(VK_MBUTTON) >= 0) then
            MouseCapture := False;
        end;
        SendButton(btn, down, SmallInt(TheMessage.LParam and $FFFF),
          SmallInt((TheMessage.LParam shr 16) and $FFFF));
        TheMessage.Result := 1;
        Exit;
      end;
  end;
  inherited WndProc(TheMessage);
end;
{$ENDIF}

procedure TRottenRdpControl.MouseMove(Shift: TShiftState; X, Y: Integer);
var
  rx, ry: Integer;
begin
  inherited MouseMove(Shift, X, Y);
  if not ToRemote(X, Y, rx, ry) then
    Exit;
  if Assigned(FOnMouse) then
    FOnMouse(PTR_FLAGS_MOVE, rx, ry);
end;

function TRottenRdpControl.DoMouseWheel(Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint): Boolean;
var
  rx, ry, flags, steps: Integer;
  p: TPoint;
begin
  Result := True;
  p := ScreenToClient(MousePos);
  if not ToRemote(p.X, p.Y, rx, ry) then
    Exit;
  // RDP loge la rotation sur 8 bits dans les bits bas du flag
  steps := Abs(WheelDelta);
  if steps > 255 then
    steps := 255;
  flags := PTR_FLAGS_WHEEL or steps;
  if WheelDelta < 0 then
    flags := PTR_FLAGS_WHEEL or PTR_FLAGS_WHEEL_NEGATIVE or
             ((-WheelDelta) and $FF);
  if Assigned(FOnMouse) then
    FOnMouse(flags, rx, ry);
end;

{$IF defined(LCLGtk2) or defined(LCLGtk3) or defined(LCLCocoa)}
// Bits 16..23 de KeyData = keycode natif, GTK2 comme Cocoa; les KF_* sont plus haut.
function HwKeycodeOf(AKeyData: PtrInt): Integer; inline;
begin
  Result := (AKeyData shr 16) and $FF;
end;

{$IFDEF LCLCocoa}
// Un modificateur Cocoa passe par flagsChanged, sans keycode: on reconstruit.
const
  MOD_SHIFT = 0; MOD_CTRL = 1; MOD_ALT = 2; MOD_CMD = 3; MOD_CAPS = 4;
  KVK_LSHIFT = $38; KVK_RSHIFT = $3C;
  KVK_LCTRL  = $3B; KVK_RCTRL  = $3E;
  KVK_LALT   = $3A; KVK_RALT   = $3D;
  KVK_LCMD   = $37; KVK_RCMD   = $36;
  KVK_CAPS   = $39;

function ModIndexOf(AVk: Word): Integer; inline;
begin
  case AVk of
    VK_SHIFT:         Result := MOD_SHIFT;
    VK_CONTROL:       Result := MOD_CTRL;
    VK_MENU:          Result := MOD_ALT;
    VK_LWIN, VK_RWIN: Result := MOD_CMD;
    VK_CAPITAL:       Result := MOD_CAPS;
  else
    Result := -1;
  end;
end;

function RightSideDown(AVk: Word): Boolean;
var
  m: LongWord;
begin
  m := MacCurrentKeyModifiers;
  case AVk of
    VK_SHIFT:   Result := (m and MAC_MOD_RSHIFT) <> 0;
    VK_CONTROL: Result := (m and MAC_MOD_RCONTROL) <> 0;
    VK_MENU:    Result := (m and MAC_MOD_ROPTION) <> 0;
  else
    Result := False;
  end;
end;

function ModifierKeycode(AVk: Word; ARight: Boolean): Integer;
begin
  case AVk of
    VK_SHIFT:
      if ARight then Result := KVK_RSHIFT else Result := KVK_LSHIFT;
    VK_CONTROL:
      if ARight then Result := KVK_RCTRL else Result := KVK_LCTRL;
    VK_MENU:
      if ARight then Result := KVK_RALT else Result := KVK_LALT;
    VK_LWIN, VK_RWIN:
      if ARight then Result := KVK_RCMD else Result := KVK_LCMD;
    VK_CAPITAL:
      Result := KVK_CAPS;
  else
    Result := -1;
  end;
end;
{$ENDIF}

procedure TRottenRdpControl.CaptureKeycode(AVk: Word; AKeyData: PtrInt;
  ADown: Boolean);
{$IFDEF LCLCocoa}
var
  idx: Integer;
  right: Boolean;
{$ENDIF}
{$IFDEF LCLGtk3}
var
  ev: PGdkEvent;
{$ENDIF}
begin
  {$IFDEF LCLGtk3}
  // KeyData ne porte pas le keycode
  ev := gtk_get_current_event;
  if ev <> nil then
  begin
    if ev^.type_ in [GDK_KEY_PRESS, GDK_KEY_RELEASE] then
      FHwKeycode := ev^.key.hardware_keycode;
    gdk_event_free(ev);
  end;
  Exit;
  {$ENDIF}
  {$IFDEF LCLCocoa}
  idx := ModIndexOf(AVk);
  if idx >= 0 then
  begin
    if ADown then
    begin
      right := RightSideDown(AVk);
      FModRight[idx] := right;
    end
    else
      right := FModRight[idx];
    FHwKeycode := ModifierKeycode(AVk, right);
    Exit;
  end;
  {$ENDIF}
  FHwKeycode := HwKeycodeOf(AKeyData);
end;

procedure TRottenRdpControl.CNKeyDown(var Message: TLMKeyDown);
begin
  CaptureKeycode(Message.CharCode, Message.KeyData, True);
  inherited;
end;

procedure TRottenRdpControl.CNSysKeyDown(var Message: TLMKeyDown);
begin
  CaptureKeycode(Message.CharCode, Message.KeyData, True);
  inherited;
end;

procedure TRottenRdpControl.CNKeyUp(var Message: TLMKeyUp);
begin
  CaptureKeycode(Message.CharCode, Message.KeyData, False);
  inherited;
end;

procedure TRottenRdpControl.CNSysKeyUp(var Message: TLMKeyUp);
begin
  CaptureKeycode(Message.CharCode, Message.KeyData, False);
  inherited;
end;
{$ENDIF}

function TRottenRdpControl.ResolveScancode(AKey: Word; out ASc: Integer;
  out AExt: Boolean): Boolean;
begin
  {$IF defined(LCLGtk2) or defined(LCLGtk3) or defined(LCLCocoa)}
  // usage unique: un keycode perime enverrait la touche du coup d'avant
  if FHwKeycode >= 0 then
  begin
    {$IF defined(LCLGtk2) or defined(LCLGtk3)}
    Result := X11KeycodeToScancode(Word(FHwKeycode), ASc, AExt);
    {$ELSE}
    Result := MacKeycodeToScancode(Word(FHwKeycode), ASc, AExt);
    {$ENDIF}
    FHwKeycode := -1;
    if Result then Exit;
  end;
  {$ENDIF}
  Result := VkToScancode(AKey, ASc, AExt);
end;

procedure TRottenRdpControl.KeyDown(var Key: Word; Shift: TShiftState);
var
  sc: Integer;
  ext: Boolean;
begin
  inherited KeyDown(Key, Shift);

  // Ctrl+Alt+Enter ne part pas, les appuis si: relacher ou le distant reste coince.
  if (Key = VK_RETURN) and (ssCtrl in Shift) and (ssAlt in Shift) then
  begin
    ReleaseKeys;
    Key := 0;
    if Assigned(FOnEscapeCapture) then
      FOnEscapeCapture(Self);
    Exit;
  end;

  {$IFDEF LCLWin32}
  DropStaleModifiers;
  {$ENDIF}
  if ResolveScancode(Key, sc, ext) then
  begin
    SendScan(KBD_FLAGS_DOWN or (Ord(ext) * KBD_FLAGS_EXTENDED), sc);
    Key := 0;
  end;
end;

procedure TRottenRdpControl.KeyUp(var Key: Word; Shift: TShiftState);
var
  sc: Integer;
  ext: Boolean;
begin
  inherited KeyUp(Key, Shift);
  if ResolveScancode(Key, sc, ext) then
  begin
    SendScan(KBD_FLAGS_RELEASE or (Ord(ext) * KBD_FLAGS_EXTENDED), sc);
    Key := 0;
  end;
end;

procedure TRottenRdpControl.WMGetDlgCode(var Message: TLMNoParams);
begin
  Message.Result := DLGC_WANTALLKEYS or DLGC_WANTTAB or DLGC_WANTARROWS or
    DLGC_WANTCHARS;
end;

end.
