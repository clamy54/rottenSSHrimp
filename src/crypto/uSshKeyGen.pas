unit uSshKeyGen;

{$mode objfpc}{$H+}

// Cles gerees au format OpenSSH: ECDSA P-384 (defaut) ou Ed25519. La cle
// privee ne touche JAMAIS le disque: scellee dans le document, remise a
// libssh2 par publickey_frommemory.

interface

uses
  SysUtils, uSecureBytes;

const
  ED25519_PK_LEN = 32;
  ED25519_SK_LEN = 64;   // seed (32) || cle publique (32), convention libsodium
  P384_POINT_LEN = 97;   // 04 || X || Y
  P384_SCALAR_LEN = 48;

type
  // La reallocation efface l'ancien bloc; Locked le tient hors du swap.
  TBuf = record
    Data: TBytes;
    Len: Integer;
    Locked: Boolean;   // mlock
  end;

  TManagedKeyType = (mktEcdsaP384, mktEd25519);

procedure GenerateManagedKeyPair(AType: TManagedKeyType; const AComment: string;
  out APrivatePem: TSecureBytes; out APublicLine: string);
procedure GenerateEd25519KeyPair(const AComment: string;
  out APrivatePem: TSecureBytes; out APublicLine: string);
procedure GenerateEcdsaP384KeyPair(const AComment: string;
  out APrivatePem: TSecureBytes; out APublicLine: string);

// Le type d'une cle deja generee, lu sur sa ligne publique.
function ManagedKeyTypeOf(const APublicLine: string;
  out AType: TManagedKeyType): Boolean;
function ManagedKeyTypeName(AType: TManagedKeyType): string;

function EncodeEd25519PublicLine(const APk: array of Byte;
  const AComment: string): string;
function EncodeEd25519PrivatePem(const APk, ASk: array of Byte;
  const AComment: string; ACheckInt: LongWord): TSecureBytes;
function EncodeEcdsaP384PublicLine(const AQ: array of Byte;
  const AComment: string): string;
function EncodeEcdsaP384PrivatePem(const AQ, AD: array of Byte;
  const AComment: string; ACheckInt: LongWord): TSecureBytes;
procedure AppendSshMpint(var B: TBuf; const AData: array of Byte);

procedure BufInit(out B: TBuf; ACapacity: Integer; ALock: Boolean = False);
procedure BufWipe(var B: TBuf);
procedure AppendRaw(var B: TBuf; const AData; ACount: Integer);
procedure AppendU32(var B: TBuf; V: LongWord);
procedure AppendSshBytes(var B: TBuf; const AData; ACount: Integer);
procedure AppendSshStr(var B: TBuf; const S: AnsiString);
procedure B64Append(var Dst: TBuf; const Src: TBytes; SrcLen: Integer);
function SanitizeComment(const S: string): string;
function B64Line(const Src: TBuf): string;

// APriv SANS bourrage: le 1,2,3... est ajoute ici, APriv est donc modifie.
function WrapOpenSshPrivatePem(const APub: TBuf; var APriv: TBuf): TSecureBytes;

implementation

uses
  ctypes, uSodiumApi, uLibcryptoApi;

const
  B64_ALPHABET: array[0..63] of Char =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  KEY_TYPE = 'ssh-ed25519';
  P384_TYPE = 'ecdsa-sha2-nistp384';
  P384_CURVE = 'nistp384';
  PEM_HEADER = '-----BEGIN OPENSSH PRIVATE KEY-----';
  PEM_FOOTER = '-----END OPENSSH PRIVATE KEY-----';
  PEM_LINE_LEN = 70;

procedure SecureZero(P: Pointer; ALen: Integer);
begin
  if ALen <= 0 then Exit;
  if Assigned(sodium_memzero) then
    sodium_memzero(P, ALen)
  else
    FillChar(P^, ALen, 0);
end;

// Le commentaire part dans l'authorized_keys distant: un CR/LF y ferait ligne.
function SanitizeComment(const S: string): string;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    if (Ord(S[i]) >= $20) and (Ord(S[i]) <> $7F) then
      Result := Result + S[i];
end;

procedure BufInit(out B: TBuf; ACapacity: Integer; ALock: Boolean = False);
begin
  B.Data := nil;
  SetLength(B.Data, ACapacity);
  B.Len := 0;
  B.Locked := ALock and Assigned(sodium_mlock);
  if B.Locked then
    sodium_mlock(@B.Data[0], Length(B.Data));
end;

procedure BufWipe(var B: TBuf);
begin
  if Length(B.Data) > 0 then
  begin
    if B.Locked and Assigned(sodium_munlock) then
      sodium_munlock(@B.Data[0], Length(B.Data))
    else
      SecureZero(@B.Data[0], Length(B.Data));
  end;
  B.Data := nil;
  B.Len := 0;
  B.Locked := False;
end;

// Pas de SetLength nu: il laisserait le secret en clair dans le tas libere.
procedure AppendRaw(var B: TBuf; const AData; ACount: Integer);
var
  need, oldLen: Integer;
  grown: TBytes;
begin
  need := B.Len + ACount;
  if need > Length(B.Data) then
  begin
    grown := nil;
    SetLength(grown, need * 2);
    if B.Len > 0 then
      Move(B.Data[0], grown[0], B.Len);
    oldLen := Length(B.Data);
    if oldLen > 0 then
    begin
      if B.Locked and Assigned(sodium_munlock) then
        sodium_munlock(@B.Data[0], oldLen)
      else
        SecureZero(@B.Data[0], oldLen);
    end;
    B.Data := grown;
    if B.Locked and Assigned(sodium_mlock) then
      sodium_mlock(@B.Data[0], Length(B.Data));
  end;
  if ACount > 0 then
    Move(AData, B.Data[B.Len], ACount);
  Inc(B.Len, ACount);
end;

procedure AppendU32(var B: TBuf; V: LongWord);
var
  raw: array[0..3] of Byte;
begin
  raw[0] := (V shr 24) and $FF;
  raw[1] := (V shr 16) and $FF;
  raw[2] := (V shr 8) and $FF;
  raw[3] := V and $FF;
  AppendRaw(B, raw[0], 4);
end;

procedure AppendSshBytes(var B: TBuf; const AData; ACount: Integer);
begin
  AppendU32(B, LongWord(ACount));
  AppendRaw(B, AData, ACount);
end;

procedure AppendSshStr(var B: TBuf; const S: AnsiString);
begin
  AppendU32(B, LongWord(Length(S)));
  if S <> '' then
    AppendRaw(B, S[1], Length(S));
end;

// RFC 4251: zeros de tete retires, un zero remis si le bit haut ferait negatif.
procedure AppendSshMpint(var B: TBuf; const AData: array of Byte);
var
  i, n: Integer;
  zero: Byte;
begin
  i := 0;
  while (i < Length(AData)) and (AData[i] = 0) do
    Inc(i);
  n := Length(AData) - i;
  zero := 0;
  if (n > 0) and (AData[i] >= $80) then
  begin
    AppendU32(B, LongWord(n + 1));
    AppendRaw(B, zero, 1);
  end
  else
    AppendU32(B, LongWord(n));
  if n > 0 then
    AppendRaw(B, AData[i], n);
end;

procedure B64Append(var Dst: TBuf; const Src: TBytes; SrcLen: Integer);
var
  i: Integer;
  b0, b1, b2: Byte;
  quad: array[0..3] of Char;
begin
  i := 0;
  while i + 2 < SrcLen do
  begin
    b0 := Src[i]; b1 := Src[i + 1]; b2 := Src[i + 2];
    quad[0] := B64_ALPHABET[b0 shr 2];
    quad[1] := B64_ALPHABET[((b0 and $03) shl 4) or (b1 shr 4)];
    quad[2] := B64_ALPHABET[((b1 and $0F) shl 2) or (b2 shr 6)];
    quad[3] := B64_ALPHABET[b2 and $3F];
    AppendRaw(Dst, quad[0], 4);
    Inc(i, 3);
  end;
  case SrcLen - i of
    1:
      begin
        b0 := Src[i];
        quad[0] := B64_ALPHABET[b0 shr 2];
        quad[1] := B64_ALPHABET[(b0 and $03) shl 4];
        quad[2] := '='; quad[3] := '=';
        AppendRaw(Dst, quad[0], 4);
      end;
    2:
      begin
        b0 := Src[i]; b1 := Src[i + 1];
        quad[0] := B64_ALPHABET[b0 shr 2];
        quad[1] := B64_ALPHABET[((b0 and $03) shl 4) or (b1 shr 4)];
        quad[2] := B64_ALPHABET[(b1 and $0F) shl 2];
        quad[3] := '=';
        AppendRaw(Dst, quad[0], 4);
      end;
  end;
end;

function B64Line(const Src: TBuf): string;
var
  b64: TBuf;
begin
  Result := '';
  if Src.Len <= 0 then Exit;
  BufInit(b64, Src.Len * 2 + 8);
  try
    B64Append(b64, Src.Data, Src.Len);
    SetString(Result, PAnsiChar(@b64.Data[0]), b64.Len);
  finally
    BufWipe(b64);
  end;
end;

function WrapOpenSshPrivatePem(const APub: TBuf; var APriv: TBuf): TSecureBytes;
var
  blob, b64, pem: TBuf;
  i, pad, col: Integer;
  lf: Byte;
begin
  // OpenSSH verifie le bourrage meme sans chiffrement
  pad := 1;
  while (APriv.Len mod 8) <> 0 do
  begin
    AppendRaw(APriv, pad, 1);
    Inc(pad);
  end;

  BufInit(blob, 512 + APub.Len + APriv.Len * 2, True);
  BufInit(b64, 1024 + (APub.Len + APriv.Len) * 3, True);
  BufInit(pem, 2048 + (APub.Len + APriv.Len) * 3, True);
  try
    AppendRaw(blob, AnsiString('openssh-key-v1'#0)[1], 15);
    AppendSshStr(blob, 'none');
    AppendSshStr(blob, 'none');
    AppendSshStr(blob, '');
    AppendU32(blob, 1);
    AppendSshBytes(blob, APub.Data[0], APub.Len);
    AppendSshBytes(blob, APriv.Data[0], APriv.Len);

    B64Append(b64, blob.Data, blob.Len);

    // LF meme sous Windows: OpenSSH n'en demord pas.
    lf := 10;
    AppendRaw(pem, AnsiString(PEM_HEADER)[1], Length(PEM_HEADER));
    AppendRaw(pem, lf, 1);
    i := 0;
    while i < b64.Len do
    begin
      col := b64.Len - i;
      if col > PEM_LINE_LEN then col := PEM_LINE_LEN;
      AppendRaw(pem, b64.Data[i], col);
      AppendRaw(pem, lf, 1);
      Inc(i, col);
    end;
    AppendRaw(pem, AnsiString(PEM_FOOTER)[1], Length(PEM_FOOTER));
    AppendRaw(pem, lf, 1);

    Result := TSecureBytes.CreateFrom(pem.Data[0], pem.Len);
  finally
    BufWipe(blob);
    BufWipe(b64);
    BufWipe(pem);
  end;
end;

procedure BuildPublicBlob(var B: TBuf; const APk: array of Byte);
begin
  AppendSshStr(B, KEY_TYPE);
  AppendSshBytes(B, APk[0], Length(APk));
end;

function EncodeEd25519PublicLine(const APk: array of Byte;
  const AComment: string): string;
var
  blob: TBuf;
  cmt: string;
begin
  if Length(APk) <> ED25519_PK_LEN then
    raise EArgumentException.Create('Ed25519 public key must be 32 bytes');
  cmt := SanitizeComment(AComment);
  BufInit(blob, 64);
  try
    BuildPublicBlob(blob, APk);
    Result := KEY_TYPE + ' ' + B64Line(blob);
    if cmt <> '' then
      Result := Result + ' ' + cmt;
  finally
    BufWipe(blob);
  end;
end;

function EncodeEd25519PrivatePem(const APk, ASk: array of Byte;
  const AComment: string; ACheckInt: LongWord): TSecureBytes;
var
  pub, priv: TBuf;
  L: Integer;
  cmt: string;
begin
  if Length(APk) <> ED25519_PK_LEN then
    raise EArgumentException.Create('Ed25519 public key must be 32 bytes');
  if Length(ASk) <> ED25519_SK_LEN then
    raise EArgumentException.Create('Ed25519 private key must be 64 bytes');
  cmt := SanitizeComment(AComment);
  L := Length(cmt);
  // Surdimensionne pour ne jamais croitre: mlock stable.
  BufInit(pub, 64);
  BufInit(priv, 512 + 4 * L, True);
  try
    BuildPublicBlob(pub, APk);

    AppendU32(priv, ACheckInt);
    AppendU32(priv, ACheckInt);
    AppendSshStr(priv, KEY_TYPE);
    AppendSshBytes(priv, APk[0], Length(APk));
    AppendSshBytes(priv, ASk[0], Length(ASk));
    AppendSshStr(priv, cmt);

    Result := WrapOpenSshPrivatePem(pub, priv);
  finally
    BufWipe(pub);
    BufWipe(priv);
  end;
end;

procedure GenerateEd25519KeyPair(const AComment: string;
  out APrivatePem: TSecureBytes; out APublicLine: string);
var
  pk: array[0..ED25519_PK_LEN - 1] of Byte;
  sk: array[0..ED25519_SK_LEN - 1] of Byte;
  check: LongWord;
begin
  SodiumEnsureLoaded;
  if crypto_sign_ed25519_keypair(@pk[0], @sk[0]) <> 0 then
    raise ESodiumError.Create('Ed25519 key generation failed');
  try
    randombytes_buf(@check, SizeOf(check));
    APublicLine := EncodeEd25519PublicLine(pk, AComment);
    APrivatePem := EncodeEd25519PrivatePem(pk, sk, AComment, check);
  finally
    sodium_memzero(@sk[0], SizeOf(sk));
    sodium_memzero(@pk[0], SizeOf(pk));
  end;
end;

procedure CheckP384Parts(const AQ, AD: array of Byte; ANeedD: Boolean);
begin
  if (Length(AQ) <> P384_POINT_LEN) or (AQ[0] <> 4) then
    raise EArgumentException.Create(
      'ECDSA P-384 public key must be a 97-byte uncompressed point');
  if ANeedD and (Length(AD) <> P384_SCALAR_LEN) then
    raise EArgumentException.Create('ECDSA P-384 private key must be 48 bytes');
end;

procedure BuildP384PublicBlob(var B: TBuf; const AQ: array of Byte);
begin
  AppendSshStr(B, P384_TYPE);
  AppendSshStr(B, P384_CURVE);
  AppendSshBytes(B, AQ[0], Length(AQ));
end;

function EncodeEcdsaP384PublicLine(const AQ: array of Byte;
  const AComment: string): string;
var
  blob: TBuf;
  cmt: string;
begin
  CheckP384Parts(AQ, [], False);
  cmt := SanitizeComment(AComment);
  BufInit(blob, 160);
  try
    BuildP384PublicBlob(blob, AQ);
    Result := P384_TYPE + ' ' + B64Line(blob);
    if cmt <> '' then
      Result := Result + ' ' + cmt;
  finally
    BufWipe(blob);
  end;
end;

function EncodeEcdsaP384PrivatePem(const AQ, AD: array of Byte;
  const AComment: string; ACheckInt: LongWord): TSecureBytes;
var
  pub, priv: TBuf;
  cmt: string;
begin
  CheckP384Parts(AQ, AD, True);
  cmt := SanitizeComment(AComment);
  BufInit(pub, 160);
  BufInit(priv, 512 + 4 * Length(cmt), True);
  try
    BuildP384PublicBlob(pub, AQ);

    AppendU32(priv, ACheckInt);
    AppendU32(priv, ACheckInt);
    BuildP384PublicBlob(priv, AQ);
    AppendSshMpint(priv, AD);
    AppendSshStr(priv, cmt);

    Result := WrapOpenSshPrivatePem(pub, priv);
  finally
    BufWipe(pub);
    BufWipe(priv);
  end;
end;

procedure GenerateEcdsaP384KeyPair(const AComment: string;
  out APrivatePem: TSecureBytes; out APublicLine: string);
var
  ctx, pkey, bn: Pointer;
  q: array[0..P384_POINT_LEN - 1] of Byte;
  d: array[0..P384_SCALAR_LEN - 1] of Byte;
  qLen: csize_t;
  check: LongWord;
  i: Integer;
  acc: Byte;
begin
  APrivatePem := nil;
  APublicLine := '';
  SodiumEnsureLoaded;
  LibcryptoEnsureLoaded;
  ctx := nil;
  pkey := nil;
  bn := nil;
  FillChar(d, SizeOf(d), 0);
  try
    ctx := EVP_PKEY_CTX_new_from_name(nil, 'EC', nil);
    if (ctx = nil) or (EVP_PKEY_keygen_init(ctx) <= 0) or
       (EVP_PKEY_CTX_set_group_name(ctx, 'P-384') <= 0) or
       (EVP_PKEY_generate(ctx, @pkey) <= 0) or (pkey = nil) then
      raise ELibcryptoError.Create('ECDSA P-384 key generation failed');
    qLen := 0;
    if (EVP_PKEY_get_octet_string_param(pkey, 'pub', @q[0], SizeOf(q),
        @qLen) <= 0) or (qLen <> P384_POINT_LEN) or (q[0] <> 4) then
      raise ELibcryptoError.Create('unexpected ECDSA P-384 public key');
    if (EVP_PKEY_get_bn_param(pkey, 'priv', @bn) <= 0) or (bn = nil) or
       (BN_bn2binpad(bn, @d[0], SizeOf(d)) <> SizeOf(d)) then
      raise ELibcryptoError.Create('unexpected ECDSA P-384 private key');
    acc := 0;
    for i := 0 to High(d) do
      acc := acc or d[i];
    if acc = 0 then
      raise ELibcryptoError.Create('unexpected ECDSA P-384 private key');
    randombytes_buf(@check, SizeOf(check));
    APublicLine := EncodeEcdsaP384PublicLine(q, AComment);
    APrivatePem := EncodeEcdsaP384PrivatePem(q, d, AComment, check);
  finally
    sodium_memzero(@d[0], SizeOf(d));
    if bn <> nil then
      BN_clear_free(bn);
    if pkey <> nil then
      EVP_PKEY_free(pkey);   // efface le scalaire de son cote
    if ctx <> nil then
      EVP_PKEY_CTX_free(ctx);
  end;
end;

procedure GenerateManagedKeyPair(AType: TManagedKeyType; const AComment: string;
  out APrivatePem: TSecureBytes; out APublicLine: string);
begin
  case AType of
    mktEd25519: GenerateEd25519KeyPair(AComment, APrivatePem, APublicLine);
  else
    GenerateEcdsaP384KeyPair(AComment, APrivatePem, APublicLine);
  end;
end;

function ManagedKeyTypeOf(const APublicLine: string;
  out AType: TManagedKeyType): Boolean;
begin
  Result := True;
  if Pos(P384_TYPE + ' ', APublicLine) = 1 then
    AType := mktEcdsaP384
  else if Pos(KEY_TYPE + ' ', APublicLine) = 1 then
    AType := mktEd25519
  else
  begin
    AType := mktEcdsaP384;
    Result := False;
  end;
end;

function ManagedKeyTypeName(AType: TManagedKeyType): string;
begin
  case AType of
    mktEd25519: Result := 'Ed25519';
  else
    Result := 'ECDSA P-384';
  end;
end;

end.
