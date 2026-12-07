unit uCredManagerWindow;

{$mode objfpc}{$H+}

// Credentials PARTAGES (managed=1) seulement.

interface

uses
  uRtMessage, Classes, SysUtils, Controls, Forms, StdCtrls, ExtCtrls, Graphics, Dialogs,
  LCLType, uThemedControls, uRshDocument, uRshModel;

procedure ShowCredentialManager(AOwner: TCustomForm; ADoc: TRshDocument;
  AModel: TRshModel; ASaveProc: TNotifyEvent);

implementation

uses
  Clipbrd, uTheme, uSecureBytes, uCryptoPolicy, uSshKeyGen, uSshCopyIdConnect,
  uNodeDialogs, uFidoPrompt, uSshFido, uFido2Api, uRtSecretEdit;

const
  MAX_KEY_BYTES = 512 * 1024;
  ROW_H = 46;

type
  TCredManagerForm = class(TForm)
  private
    FDoc: TRshDocument;
    FModel: TRshModel;
    FSaveProc: TNotifyEvent;
    FList: TListBox;
    FCreds: TRshCredentialList;
    FBtnNew, FBtnEdit, FBtnDup, FBtnRotate, FBtnDelete: TThemedButton;
    FBusy: Boolean;
    procedure PersistAndReload(const APreferUuid: string = '');
    procedure Reload(const APreferUuid: string = '');
    procedure ListDrawItem(Control: TWinControl; Index: Integer;
      ARect: TRect; State: TOwnerDrawState);
    procedure ListDblClick(Sender: TObject);
    procedure ListSelect(Sender: TObject; User: Boolean);
    function SelectedUuid: string;
    procedure NewClick(Sender: TObject);
    procedure EditClick(Sender: TObject);
    procedure DupClick(Sender: TObject);
    procedure RotateClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure SyncButtons;
  public
    constructor CreateFor(AOwner: TComponent; ADoc: TRshDocument;
      AModel: TRshModel; ASaveProc: TNotifyEvent);
    destructor Destroy; override;
  end;

  TCredEditForm = class(TForm)
  private
    FModel: TRshModel;
    FUuid: string;          // '' = creation
    FNameEdit, FUserEdit, FDomainEdit, FKeyEdit: TEdit;
    FPassEdit, FPhraseEdit: TRtSecretEdit;
    FPubEdit: TEdit;
    FAuthCombo: TThemedCombo;
    FKeyTypeCombo: TThemedCombo;   // cle geree pas encore generee seulement
    FPassEye, FKeyBrowse, FPubCopy: TThemedButton;
    FLblUser, FLblDomain, FLblPass, FLblKey, FLblPhrase,
      FLblPub, FLblPubHint: TLabel;
    FUvCheck: TThemedCheck;
    FHasStoredKey: Boolean;
    FPublicKey: string;
    // Changer de type repart de zero (un PEM ne devient pas un key handle
    // FIDO2); revenir au type d'origine retrouve la cle.
    FOrigAuth: TAuthType;
    FOrigPublicKey: string;
    FOrigHasKey: Boolean;
    // fige a l'enrolement: le drapeau vit dans le key handle, pas chez nous
    FSkFlags: Byte;
    procedure AuthChanged(Sender: TObject);
    procedure EyeClick(Sender: TObject);
    procedure BrowseClick(Sender: TObject);
    procedure CopyPubClick(Sender: TObject);
    procedure OkClick(Sender: TObject);
    procedure UpdateRows;
  protected
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
  public
    constructor CreateFor(AOwner: TComponent; AModel: TRshModel;
      const AUuid: string);
    destructor Destroy; override;
  end;

{ dupliques de uNodeDialogs, prives la-bas }

function TakeSecret(AEdit: TRtSecretEdit): TSecureBytes;
var
  raw: RawByteString;
begin
  Result := nil;
  AEdit.GetSecret(raw);
  if raw = '' then Exit;
  try
    Result := TSecureBytes.CreateFrom(raw[1], Length(raw));
  finally
    RtWipeSecret(raw);
  end;
end;

procedure WipeEdit(AEdit: TRtSecretEdit);
begin
  if AEdit <> nil then AEdit.Wipe;
end;

// seule source de l'ordre du combo: ne jamais coder un indice en dur ailleurs
const
  COMBO_AUTH: array[0..3] of TAuthType =
    (atPassword, atSshKey, atManagedKey, atFidoKey);
  KEY_TYPES: array[0..1] of TManagedKeyType = (mktEcdsaP384, mktEd25519);

function KeyTypeOfCombo(AIndex: Integer): TManagedKeyType;
begin
  if (AIndex >= Low(KEY_TYPES)) and (AIndex <= High(KEY_TYPES)) then
    Result := KEY_TYPES[AIndex]
  else
    Result := mktEcdsaP384;
end;

function AuthOfCombo(AIndex: Integer): TAuthType;
begin
  if (AIndex >= Low(COMBO_AUTH)) and (AIndex <= High(COMBO_AUTH)) then
    Result := COMBO_AUTH[AIndex]
  else
    Result := atPassword;
end;

function ComboOfAuth(A: TAuthType): Integer;
var
  i: Integer;
begin
  for i := Low(COMBO_AUTH) to High(COMBO_AUTH) do
    if COMBO_AUTH[i] = A then
      Exit(i);
  Result := 0;
end;

function LoadKeyFile(const APath: string; out AKey: TSecureBytes;
  out AErr: string): Boolean;
var
  fs: TFileStream;
  tmp: TBytes;
  n: Int64;
begin
  Result := False; AKey := nil; AErr := '';
  if not FileExists(APath) then
  begin AErr := 'Key file not found.'; Exit; end;
  fs := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
  try
    // taille lue UNE FOIS: en fmShareDenyNone, elle bouge sous nos pieds
    n := fs.Size;
    if (n = 0) or (n > MAX_KEY_BYTES) then
    begin AErr := 'Invalid private key file (empty or too large).'; Exit; end;
    SetLength(tmp, n);
    fs.ReadBuffer(tmp[0], n);
    try
      AKey := TSecureBytes.CreateFrom(tmp[0], Length(tmp));
      Result := True;
    finally
      FillChar(tmp[0], Length(tmp), 0);
    end;
  finally
    fs.Free;
  end;
end;

function MakeLabel(AParent: TWinControl; const ACaption: string;
  ALeft, ATop: Integer): TLabel;
begin
  Result := TLabel.Create(AParent);
  Result.Parent := AParent;
  Result.Left := ALeft;
  Result.Top := ATop;
  Result.Caption := ACaption;
end;

function MakeEdit(AParent: TWinControl; ATop, AWidth: Integer;
  APassword: Boolean): TEdit;
begin
  if APassword then Result := TRtSecretEdit.Create(AParent)
  else Result := TEdit.Create(AParent);
  Result.Parent := AParent;
  Result.Left := 20;
  Result.Top := ATop;
  Result.Width := AWidth;
  Result.Height := 26;
  Result.Anchors := [akLeft, akTop, akRight];
end;

constructor TCredEditForm.CreateFor(AOwner: TComponent; AModel: TRshModel;
  const AUuid: string);
var
  cur: TRshCredential;
  back: TSecureBytes;
  s: string;
  fullW, authY, btnY: Integer;
begin
  inherited CreateNew(AOwner);
  FModel := AModel;
  FUuid := AUuid;
  BorderStyle := bsDialog;
  Position := poOwnerFormCenter;
  // Cocoa: ClientWidth est fiable des la creation, ClientHeight non
  ClientWidth := 440;
  if AUuid = '' then Caption := 'New Managed Credential'
  else Caption := 'Edit Managed Credential';
  fullW := ClientWidth - 40;

  MakeLabel(Self, 'Name', 20, 12);
  FNameEdit := MakeEdit(Self, 30, fullW, False);

  MakeLabel(Self, 'Authentication', 20, 62);
  FAuthCombo := TThemedCombo.Create(Self);
  FAuthCombo.Parent := Self;
  FAuthCombo.Left := 20;
  FAuthCombo.Top := 80;
  FAuthCombo.Width := fullW;
  FAuthCombo.Anchors := [akLeft, akTop, akRight];
  FAuthCombo.Style := csDropDownList;
  FAuthCombo.Items.Add('Password');
  FAuthCombo.Items.Add('Existing private key');
  FAuthCombo.Items.Add('Managed SSH key');
  FAuthCombo.Items.Add('FIDO2 security key (hardware)');
  FAuthCombo.OnChange := @AuthChanged;

  FLblUser := MakeLabel(Self, 'Username (optional)', 20, 116);
  FUserEdit := MakeEdit(Self, 134, fullW, False);

  FLblDomain := MakeLabel(Self, 'Domain (optional, RDP)', 20, 170);
  FDomainEdit := MakeEdit(Self, 188, fullW, False);

  authY := 224;
  FLblPass := MakeLabel(Self, 'Password', 20, authY);
  FPassEdit := TRtSecretEdit(MakeEdit(Self, authY + 18, fullW - 30, True));
  FPassEye := TThemedButton.Create(Self);
  FPassEye.Parent := Self;
  FPassEye.SetBounds(ClientWidth - 20 - 26, authY + 18, 26, 26);
  FPassEye.Anchors := [akTop, akRight];
  FPassEye.TabStop := False;
  FPassEye.OnClick := @EyeClick;
  FPassEye.Glyph := tbgEye;

  FLblKey := MakeLabel(Self, 'Private key file', 20, authY);
  FKeyEdit := TEdit.Create(Self);
  FKeyEdit.Parent := Self;
  FKeyEdit.Left := 20;
  FKeyEdit.Top := authY + 18;
  FKeyEdit.Width := fullW - 92;
  FKeyEdit.Height := 26;
  FKeyEdit.Anchors := [akLeft, akTop, akRight];
  FKeyBrowse := TThemedButton.Create(Self);
  FKeyBrowse.Parent := Self;
  FKeyBrowse.Caption := 'Browse…';
  FKeyBrowse.SetBounds(ClientWidth - 20 - 84, authY + 18, 84, 26);
  FKeyBrowse.Anchors := [akTop, akRight];
  FKeyBrowse.OnClick := @BrowseClick;
  FLblPhrase := MakeLabel(Self, 'Key passphrase (optional)', 20, authY + 52);
  FPhraseEdit := TRtSecretEdit(MakeEdit(Self, authY + 70, fullW, True));

  // seule la PUBLIQUE s'affiche et se copie; la privee reste scellee
  FLblPub := MakeLabel(Self, 'Public key', 20, authY);
  FPubEdit := TEdit.Create(Self);
  FPubEdit.Parent := Self;
  FPubEdit.Left := 20;
  FPubEdit.Top := authY + 18;
  FPubEdit.Width := fullW - 72;
  FPubEdit.Height := 26;
  FPubEdit.Anchors := [akLeft, akTop, akRight];
  FPubEdit.ReadOnly := True;
  FPubCopy := TThemedButton.Create(Self);
  FPubCopy.Parent := Self;
  FPubCopy.Caption := 'Copy';
  FPubCopy.SetBounds(ClientWidth - 20 - 64, authY + 18, 64, 26);
  FPubCopy.Anchors := [akTop, akRight];
  FPubCopy.OnClick := @CopyPubClick;
  FLblPubHint := MakeLabel(Self, '', 20, authY + 52);
  FLblPubHint.AutoSize := False;
  FLblPubHint.WordWrap := True;
  FLblPubHint.SetBounds(20, authY + 52, fullW, 36);
  FLblPubHint.Tag := THEME_TAG_SECONDARY;

  // Decochee, comme ssh-keygen: le toucher suffit contre l'usage a distance,
  // le PIN ne sert que contre le vol du token.
  FUvCheck := TThemedCheck.Create(Self);
  FUvCheck.Parent := Self;
  FUvCheck.Left := 20;
  FUvCheck.Width := fullW;
  FUvCheck.Caption := 'Require the security key PIN on every use';
  FUvCheck.Visible := False;
  FUvCheck.Top := authY + 92;

  // meme place que la case FIDO2: jamais visibles ensemble. Ordre = KEY_TYPES.
  FKeyTypeCombo := TThemedCombo.Create(Self);
  FKeyTypeCombo.Parent := Self;
  FKeyTypeCombo.Left := 20;
  FKeyTypeCombo.Top := authY + 92;
  FKeyTypeCombo.Width := fullW;
  FKeyTypeCombo.Anchors := [akLeft, akTop, akRight];
  FKeyTypeCombo.Style := csDropDownList;
  FKeyTypeCombo.Items.Add('Key type: ECDSA P-384 (default)');
  FKeyTypeCombo.Items.Add('Key type: Ed25519');
  FKeyTypeCombo.ItemIndex := 0;
  FKeyTypeCombo.Visible := False;

  btnY := authY + 92 + 26 + 16;
  with TThemedButton.Create(Self) do
  begin
    Parent := Self;
    Caption := 'Cancel';
    ModalResult := mrCancel;
    SetBounds(20 + fullW - 96 - 10 - 96, btnY, 96, 30);
  end;
  with TThemedButton.Create(Self) do
  begin
    Parent := Self;
    Caption := 'Save';
    Default := True;
    SetBounds(20 + fullW - 96, btnY, 96, 30);
    OnClick := @OkClick;
  end;
  ClientHeight := btnY + 30 + 16;
  ApplyUiFont(Self);
  ThemeControls(Self);
  KeyPreview := True;

  FAuthCombo.ItemIndex := 0;
  if AUuid <> '' then
  begin
    cur := FModel.GetCredential(AUuid);
    try
      FNameEdit.Text := cur.DisplayName;
      FUserEdit.Text := cur.Username;
      FDomainEdit.Text := cur.DomainName;
      FKeyEdit.Text := cur.KeyPathHint;
      FHasStoredKey := cur.HasPrivateKey;
      FPublicKey := cur.PublicKey;
      FOrigAuth := cur.AuthType;
      FOrigPublicKey := cur.PublicKey;
      FOrigHasKey := cur.HasPrivateKey;
      FAuthCombo.ItemIndex := ComboOfAuth(cur.AuthType);
      if cur.HasPassword and
         FModel.GetSecret(AUuid, FIELD_CRED_PASSWORD, back) then
        try
          SetString(s, PAnsiChar(back.Data), back.Len);
          FPassEdit.SetSecret(s);
        finally
          RtWipeSecret(s);
          back.Free;
        end;
    finally
      cur.Free;
    end;
  end;
  UpdateRows;
end;

procedure TCredEditForm.UpdateRows;
var
  isKey, isManaged, isFido, hidePass: Boolean;
  keyType: TManagedKeyType;
begin
  isKey := AuthOfCombo(FAuthCombo.ItemIndex) = atSshKey;
  isManaged := AuthOfCombo(FAuthCombo.ItemIndex) = atManagedKey;
  isFido := AuthOfCombo(FAuthCombo.ItemIndex) = atFidoKey;
  hidePass := isKey or isManaged or isFido;
  FLblPass.Visible := not hidePass;
  FPassEdit.Visible := not hidePass;
  FPassEye.Visible := not hidePass;
  FLblKey.Visible := isKey;
  FKeyEdit.Visible := isKey;
  FKeyBrowse.Visible := isKey;
  FLblPhrase.Visible := isKey;
  FPhraseEdit.Visible := isKey;
  FLblPub.Visible := isManaged or isFido;
  FPubEdit.Visible := isManaged or isFido;
  FPubCopy.Visible := isManaged or isFido;
  FLblPubHint.Visible := isManaged or isFido;
  // enrolee, la case est figee: le drapeau est scelle dans le key handle (Rotate)
  FUvCheck.Visible := isFido;
  FUvCheck.Enabled := isFido and (FPublicKey = '');
  FKeyTypeCombo.Visible := isManaged and (FPublicKey = '');
  if isManaged then
  begin
    FPubEdit.Text := FPublicKey;
    FPubCopy.Enabled := FPublicKey <> '';
    if FPublicKey = '' then
      FLblPubHint.Caption := 'A new key pair will be generated on save.'
    else if ManagedKeyTypeOf(FPublicKey, keyType) then
      FLblPubHint.Caption := ManagedKeyTypeName(keyType) +
        ' key. The private key stays sealed in the document.'
    else
      FLblPubHint.Caption := 'The private key stays sealed in the document.';
  end
  else if isFido then
  begin
    FPubEdit.Text := FPublicKey;
    FPubCopy.Enabled := FPublicKey <> '';
    if not FidoAvailable then
      FLblPubHint.Caption := 'Unavailable: ' + Fido2LoadError
    else if FPublicKey = '' then
      FLblPubHint.Caption := 'Saving enrols a key on your security key: ' +
        'you will be asked to touch it.'
    else
      FLblPubHint.Caption := 'The private key never leaves the security key; ' +
        'the document only holds its handle. Every connection needs a touch.';
  end;
  if isManaged or isFido then FLblUser.Caption := 'Username'
  else FLblUser.Caption := 'Username (optional)';
  FLblDomain.Visible := not hidePass;
  FDomainEdit.Visible := not hidePass;
  Invalidate;
end;

procedure TCredEditForm.AuthChanged(Sender: TObject);
begin
  if AuthOfCombo(FAuthCombo.ItemIndex) = FOrigAuth then
  begin
    FPublicKey := FOrigPublicKey;
    FHasStoredKey := FOrigHasKey;
  end
  else
  begin
    // sinon: nouveau type, ancienne cle, identifiant inutilisable
    FPublicKey := '';
    FHasStoredKey := False;
  end;
  UpdateRows;
end;

procedure TCredEditForm.KeyDown(var Key: Word; Shift: TShiftState);
begin
  if (Key = VK_ESCAPE) and (Shift = []) then
  begin
    Key := 0;
    ModalResult := mrCancel;
    Exit;
  end;
  if (Key = VK_RETURN) and (Shift = []) and
     not (ActiveControl is TThemedButton) then
  begin
    Key := 0;
    OkClick(nil);
    Exit;
  end;
  inherited KeyDown(Key, Shift);
end;

procedure TCredEditForm.EyeClick(Sender: TObject);
begin
  FPassEdit.Revealed := not FPassEdit.Revealed;
  if FPassEdit.Revealed then
    FPassEye.Glyph := tbgEyeCrossed
  else
    FPassEye.Glyph := tbgEye;
end;

procedure TCredEditForm.CopyPubClick(Sender: TObject);
begin
  if FPublicKey <> '' then
    Clipboard.AsText := FPublicKey;
end;

procedure TCredEditForm.BrowseClick(Sender: TObject);
var
  dlg: TOpenDialog;
begin
  dlg := TOpenDialog.Create(Self);
  try
    dlg.Title := 'Select a private key file';
    if dlg.Execute then
      FKeyEdit.Text := dlg.FileName;
  finally
    dlg.Free;
  end;
end;

procedure TCredEditForm.OkClick(Sender: TObject);
var
  dispName, user, domain, keyPath, err, uuid, pubLine, algName: string;
  isKey, isManaged, isFido: Boolean;
  pw, key, phrase, pem: TSecureBytes;
  authType: TAuthType;
begin
  dispName := Trim(FNameEdit.Text);
  if dispName = '' then
  begin
    RtMessageDlg('Credential Manager', 'A name is required.', mtError, [mbOK], 0);
    Exit;
  end;
  user := Trim(FUserEdit.Text);
  domain := Trim(FDomainEdit.Text);
  authType := AuthOfCombo(FAuthCombo.ItemIndex);
  isKey := authType = atSshKey;
  isManaged := authType = atManagedKey;
  isFido := authType = atFidoKey;
  if (isManaged or isFido) and (user = '') then
  begin
    RtMessageDlg('Credential Manager',
      'A username is required for a managed SSH key.', mtError, [mbOK], 0);
    Exit;
  end;
  if isFido and (not FidoAvailable) then
  begin
    RtMessageDlg('Credential Manager', FidoUnavailableMessage,
      mtError, [mbOK], 0);
    Exit;
  end;

  // enrolement AVANT toute ecriture: annule, il laisserait un identifiant orphelin
  pem := nil;
  if isFido and (FPublicKey = '') then
  begin
    if not EnrollFidoKeyWithDialog(Self, user, FUvCheck.Checked,
      pem, pubLine, algName, err) then
    begin
      if err <> '' then
        RtMessageDlg('Credential Manager', err, mtError, [mbOK], 0);
      Exit;
    end;
  end
  else if isManaged and (FPublicKey = '') then
  begin
    try
      GenerateManagedKeyPair(KeyTypeOfCombo(FKeyTypeCombo.ItemIndex),
        user + '@rottensshrimp', pem, pubLine);
    except
      on E: Exception do
      begin
        RtMessageDlg('Credential Manager', 'The key pair could not be ' +
          'generated: ' + E.Message, mtError, [mbOK], 0);
        Exit;
      end;
    end;
  end;
  pw := nil; key := nil; phrase := nil;
  try
    keyPath := '';
    if isManaged or isFido then
    begin
      // rien a lire ici: la cle est generee, ou elle vit dans le token
    end
    else if isKey then
    begin
      keyPath := Trim(FKeyEdit.Text);
      if keyPath <> '' then
      begin
        if not LoadKeyFile(keyPath, key, err) then
        begin
          RtMessageDlg('Credential Manager', err, mtError, [mbOK], 0);
          Exit;
        end;
      end
      else if (FUuid = '') or (not FHasStoredKey) then
      begin
        RtMessageDlg('Credential Manager', 'Pick a private key file.',
          mtError, [mbOK], 0);
        Exit;
      end;
      phrase := TakeSecret(FPhraseEdit);
    end
    else
      pw := TakeSecret(FPassEdit);
    try
      if FUuid = '' then
      begin
        uuid := FModel.CreateCredential(dispName, authType, user, domain,
          keyPath, pw, key, phrase, True);   // AManaged
        // adopte tout de suite: sinon un Save apres echec fait un doublon
        FUuid := uuid;
      end
      else
      begin
        uuid := FUuid;
        // secrets nil = inchanges
        FModel.UpdateCredential(FUuid, dispName, authType, user, domain,
          keyPath, pw, key, phrase);
      end;
      // FIDO2: deja sur le token; si ceci leve, elle y reste orpheline, sans plus
      if (isManaged or isFido) and (pem <> nil) then
      begin
        FModel.SetManagedKeyPair(uuid, pem, pubLine);
        FPublicKey := pubLine;
      end;
    except
      on E: Exception do
      begin
        RtMessageDlg('Credential Manager', E.Message, mtError, [mbOK], 0);
        Exit;
      end;
    end;
    ModalResult := mrOk;
  finally
    pw.Free; key.Free; phrase.Free; pem.Free;
  end;
end;

destructor TCredEditForm.Destroy;
begin
  WipeEdit(FPassEdit);
  WipeEdit(FPhraseEdit);
  inherited Destroy;
end;

constructor TCredManagerForm.CreateFor(AOwner: TComponent; ADoc: TRshDocument;
  AModel: TRshModel; ASaveProc: TNotifyEvent);
const
  W = 540;
  H = 420;
  BTN_Y = H - 44;
var
  bx: Integer;

  function AddBtn(const ACap: string; AHandler: TNotifyEvent): TThemedButton;
  begin
    Result := TThemedButton.Create(Self);
    Result.Parent := Self;
    Result.Caption := ACap;
    Result.SetBounds(bx, BTN_Y, 96, 30);
    Result.OnClick := AHandler;
    Inc(bx, 104);
  end;

begin
  inherited CreateNew(AOwner);
  FDoc := ADoc;
  FModel := AModel;
  FSaveProc := ASaveProc;
  Caption := 'Credential Manager';
  BorderStyle := bsSingle;
  Position := poOwnerFormCenter;
  ClientWidth := W;

  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(14, 14, W - 28, BTN_Y - 14 - 10);
  FList.Style := lbOwnerDrawFixed;
  FList.BorderStyle := bsNone;
  FList.Color := clPanelBg;
  FList.ItemHeight := ROW_H;
  FList.OnDrawItem := @ListDrawItem;
  FList.OnDblClick := @ListDblClick;
  FList.OnSelectionChange := @ListSelect;

  bx := 14;
  FBtnNew := AddBtn('New', @NewClick);
  FBtnEdit := AddBtn('Edit', @EditClick);
  FBtnDup := AddBtn('Duplicate', @DupClick);
  FBtnRotate := AddBtn('Rotate', @RotateClick);
  FBtnDelete := AddBtn('Delete', @DeleteClick);
  ClientHeight := H;
  ApplyUiFont(Self);
  ThemeControls(Self);

  Reload;
end;

destructor TCredManagerForm.Destroy;
begin
  FreeAndNil(FCreds);
  inherited Destroy;
end;

procedure TCredManagerForm.PersistAndReload(const APreferUuid: string);
begin
  if Assigned(FSaveProc) then FSaveProc(Self);
  Reload(APreferUuid);
end;

procedure TCredManagerForm.Reload(const APreferUuid: string);
var
  i, keep: Integer;
  wantUuid: string;
begin
  if APreferUuid <> '' then wantUuid := APreferUuid
  else wantUuid := SelectedUuid;
  FreeAndNil(FCreds);
  FCreds := FModel.ListManagedCredentials;
  FList.Items.BeginUpdate;
  try
    FList.Items.Clear;
    for i := 0 to FCreds.Count - 1 do
      FList.Items.Add(FCreds[i].Uuid);
  finally
    FList.Items.EndUpdate;
  end;
  keep := FList.Items.IndexOf(wantUuid);
  if (keep < 0) and (FList.Count > 0) then keep := 0;
  FList.ItemIndex := keep;
  SyncButtons;
end;

function TCredManagerForm.SelectedUuid: string;
begin
  Result := '';
  if (FList <> nil) and (FList.ItemIndex >= 0) and
     (FList.ItemIndex < FList.Count) then
    Result := FList.Items[FList.ItemIndex];
end;

procedure TCredManagerForm.SyncButtons;
var
  has: Boolean;
begin
  // Cocoa oublie OnSelectionChange: on active sur presence, pas sur selection
  has := (FList <> nil) and (FList.Count > 0) and (not FBusy);
  FBtnNew.Enabled := not FBusy;
  FBtnEdit.Enabled := has;
  FBtnDup.Enabled := has;
  FBtnRotate.Enabled := has;
  FBtnDelete.Enabled := has;
end;

procedure TCredManagerForm.ListSelect(Sender: TObject; User: Boolean);
begin
  SyncButtons;
end;

procedure TCredManagerForm.ListDrawItem(Control: TWinControl; Index: Integer;
  ARect: TRect; State: TOwnerDrawState);
var
  c: TRshCredential;
  cv: TCanvas;
  selected: Boolean;
  authTxt, sub: string;
  users: Integer;
  keyType: TManagedKeyType;
begin
  cv := FList.Canvas;
  cv.Brush.Style := bsSolid;
  if (odSelected in State) then cv.Brush.Color := clSelActive
  else cv.Brush.Color := clPanelBg;
  cv.FillRect(ARect);
  if (Index < 0) or (Index >= FCreds.Count) then Exit;
  c := FCreds[Index];
  selected := odSelected in State;

  cv.Brush.Style := bsClear;
  cv.Font := FList.Font;
  if selected then cv.Font.Color := clSelText else cv.Font.Color := clAppFg;
  cv.Font.Style := [fsBold];
  cv.TextOut(ARect.Left + 12, ARect.Top + 6, c.DisplayName);
  cv.Font.Style := [];
  if c.AuthType = atManagedKey then
  begin
    if not c.HasPrivateKey then authTxt := 'managed SSH key (not generated)'
    else if ManagedKeyTypeOf(c.PublicKey, keyType) then
      authTxt := 'managed SSH key (' + ManagedKeyTypeName(keyType) + ')'
    else authTxt := 'managed SSH key';
  end
  else if c.AuthType = atFidoKey then
  begin
    if not c.HasPrivateKey then authTxt := 'FIDO2 security key (not enrolled)'
    else if Pos('sk-ecdsa', c.PublicKey) = 1 then
      authTxt := 'FIDO2 security key (ECDSA)'
    else authTxt := 'FIDO2 security key (Ed25519)';
  end
  else if c.AuthType = atSshKey then authTxt := 'SSH key'
  else if c.HasPassword then authTxt := 'password'
  else authTxt := 'prompt';
  users := Length(FModel.CredentialUsage(c.Uuid));
  sub := authTxt;
  if c.Username <> '' then sub := sub + '   ·   ' + c.Username;
  if users = 1 then sub := sub + '   ·   1 host'
  else sub := sub + Format('   ·   %d hosts', [users]);
  if selected then cv.Font.Color := clSelText
  else cv.Font.Color := clTextSecondary;
  cv.TextOut(ARect.Left + 12, ARect.Top + 25, sub);

  cv.Pen.Color := clPanelGrid;
  cv.Line(ARect.Left, ARect.Bottom - 1, ARect.Right, ARect.Bottom - 1);
end;

procedure TCredManagerForm.ListDblClick(Sender: TObject);
begin
  EditClick(Sender);
end;

procedure TCredManagerForm.NewClick(Sender: TObject);
var
  dlg: TCredEditForm;
begin
  if FBusy then Exit;
  dlg := TCredEditForm.CreateFor(Self, FModel, '');
  try
    if dlg.ShowModal = mrOk then PersistAndReload;
  finally
    dlg.Free;
  end;
end;

procedure TCredManagerForm.EditClick(Sender: TObject);
var
  dlg: TCredEditForm;
  uuid: string;
begin
  if FBusy then Exit;
  uuid := SelectedUuid;
  if uuid = '' then Exit;
  dlg := TCredEditForm.CreateFor(Self, FModel, uuid);
  try
    if dlg.ShowModal = mrOk then PersistAndReload(uuid);
  finally
    dlg.Free;
  end;
end;

procedure TCredManagerForm.DupClick(Sender: TObject);
var
  uuid, newUuid: string;
begin
  if FBusy then Exit;
  uuid := SelectedUuid;
  if uuid = '' then Exit;
  newUuid := '';
  try
    newUuid := FModel.DuplicateCredential(uuid);
  except
    on E: Exception do
      RtMessageDlg('Credential Manager', E.Message, mtError, [mbOK], 0);
  end;
  PersistAndReload(newUuid);
end;

procedure TCredManagerForm.RotateClick(Sender: TObject);
var
  uuid, summary, err, msg: string;
  c: TRshCredential;
  hostCount: Integer;
  isFido: Boolean;
begin
  isFido := False;
  if FBusy then Exit;
  uuid := SelectedUuid;
  if uuid = '' then Exit;
  c := FModel.GetCredential(uuid);
  try
    if (not IsManagedKeyType(c.AuthType)) or (c.PublicKey = '') or
       (not c.HasPrivateKey) then
    begin
      RtMessageDlg('Rotate Managed Key',
        'Only a managed SSH key with a generated pair can be rotated.',
        mtError, [mbOK], 0);
      Exit;
    end;
    isFido := c.AuthType = atFidoKey;
  finally
    c.Free;
  end;

  hostCount := Length(FModel.CredentialSshHosts(uuid));
  if hostCount = 0 then
    msg := 'Generate a new key pair for this credential?' + LineEnding +
      'No SSH host references it, so nothing will be pushed.'
  else
    msg := Format('Rotate the key pair and update %d SSH host(s)?',
      [hostCount]) + LineEnding + LineEnding +
      'The new key is installed on every host first (authenticated with ' +
      'the current key), and only then the old key is removed. If any host ' +
      'cannot be updated, nothing changes.';
  if isFido then
    msg := msg + LineEnding + LineEnding +
      'A new key is enrolled on your security key, then every host is ' +
      'contacted twice: expect one touch for the enrolment and one per host ' +
      'and per pass.';
  if RtMessageDlg('Rotate Managed Key', msg, mtConfirmation,
    [mbYes, mbNo], 0) <> mrYes then Exit;

  // FBusy: la fenetre d'attente pompe les messages, un second clic s'y imbrique
  FBusy := True;
  SyncButtons;
  try
    if RotateManagedKey(FDoc, FModel, uuid, FSaveProc, summary, err) then
    begin
      PersistAndReload(uuid);
      RtMessageDlg('Rotate Managed Key', summary, mtInformation, [mbOK], 0);
    end
    else
    begin
      // meme en echec: des cles d'hote ont pu etre approuvees en route
      PersistAndReload(uuid);
      if err <> '' then
        RtMessageDlg('Rotate Managed Key', err, mtError, [mbOK], 0);
    end;
  finally
    FBusy := False;
    SyncButtons;
  end;
end;

procedure TCredManagerForm.DeleteClick(Sender: TObject);
var
  uuid: string;
  usage: TStringArray;
  hosts: string;
  i: Integer;
begin
  if FBusy then Exit;
  uuid := SelectedUuid;
  if uuid = '' then Exit;
  usage := FModel.CredentialUsage(uuid);
  if Length(usage) > 0 then
  begin
    hosts := '';
    for i := 0 to High(usage) do
    begin
      if i > 0 then hosts := hosts + ', ';
      hosts := hosts + usage[i];
      if i >= 5 then begin hosts := hosts + '…'; Break; end;
    end;
    RtMessageDlg('Credential Manager',
      Format('This credential is still assigned to %d host(s): %s' + LineEnding +
        LineEnding + 'Unassign it from them first, then delete it.',
        [Length(usage), hosts]), mtError, [mbOK], 0);
    Exit;
  end;
  if RtQuestionDlg('Credential Manager', 'Delete this managed credential?',
     mtConfirmation, [mrYes, 'Delete', mrNo, 'Cancel', 'IsCancel'], 0)
     <> mrYes then Exit;
  try
    FModel.DeleteCredential(uuid, dsFail);
  except
    on E: Exception do
      RtMessageDlg('Credential Manager', E.Message, mtError, [mbOK], 0);
  end;
  PersistAndReload;
end;

procedure ShowCredentialManager(AOwner: TCustomForm; ADoc: TRshDocument;
  AModel: TRshModel; ASaveProc: TNotifyEvent);
var
  f: TCredManagerForm;
begin
  f := TCredManagerForm.CreateFor(AOwner, ADoc, AModel, ASaveProc);
  try
    f.ShowModal;
  finally
    f.Free;
  end;
end;

end.
