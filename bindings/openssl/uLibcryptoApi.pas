unit uLibcryptoApi;

{$mode objfpc}{$H+}

// Le libcrypto que libssh2 tire deja, pour generer des cles ECDSA: libsodium
// ignore les courbes NIST. API OpenSSL 3 seulement, sans fonction variadique.
// Chemins absolus: dossier de l'appli puis systeme. JAMAIS le cwd ni PATH.

interface

uses
  SysUtils, ctypes;

type
  ELibcryptoError = class(Exception);

  TEVP_PKEY_CTX_new_from_name = function(libctx: Pointer; name: PAnsiChar;
    propquery: PAnsiChar): Pointer; cdecl;
  TEVP_PKEY_CTX_free = procedure(ctx: Pointer); cdecl;
  TEVP_PKEY_keygen_init = function(ctx: Pointer): cint; cdecl;
  TEVP_PKEY_CTX_set_group_name = function(ctx: Pointer;
    name: PAnsiChar): cint; cdecl;
  TEVP_PKEY_generate = function(ctx: Pointer; ppkey: PPointer): cint; cdecl;
  TEVP_PKEY_free = procedure(pkey: Pointer); cdecl;
  TEVP_PKEY_get_octet_string_param = function(pkey: Pointer;
    key_name: PAnsiChar; buf: PByte; max_buf_sz: csize_t;
    out_len: pcsize_t): cint; cdecl;
  TEVP_PKEY_get_bn_param = function(pkey: Pointer; key_name: PAnsiChar;
    bn: PPointer): cint; cdecl;
  TBN_bn2binpad = function(a: Pointer; to_: PByte; tolen: cint): cint; cdecl;
  TBN_clear_free = procedure(a: Pointer); cdecl;
  TOpenSSL_version_num = function: culong; cdecl;

var
  EVP_PKEY_CTX_new_from_name: TEVP_PKEY_CTX_new_from_name = nil;
  EVP_PKEY_CTX_free: TEVP_PKEY_CTX_free = nil;
  EVP_PKEY_keygen_init: TEVP_PKEY_keygen_init = nil;
  EVP_PKEY_CTX_set_group_name: TEVP_PKEY_CTX_set_group_name = nil;
  EVP_PKEY_generate: TEVP_PKEY_generate = nil;
  EVP_PKEY_free: TEVP_PKEY_free = nil;
  EVP_PKEY_get_octet_string_param: TEVP_PKEY_get_octet_string_param = nil;
  EVP_PKEY_get_bn_param: TEVP_PKEY_get_bn_param = nil;
  BN_bn2binpad: TBN_bn2binpad = nil;
  BN_clear_free: TBN_clear_free = nil;
  OpenSSL_version_num: TOpenSSL_version_num = nil;

// Idempotent. Leve ELibcryptoError si la lib, un symbole ou OpenSSL 3 manque.
procedure LibcryptoEnsureLoaded;

implementation

uses
  dynlibs;

var
  GLib: TLibHandle = NilHandle;
  GReady: Boolean = False;
  GInitLock: TRTLCriticalSection;

function AbsCandidate(const P: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := ((Length(P) >= 3) and (P[2] = ':') and
             ((P[3] = '\') or (P[3] = '/'))) or
            ((Length(P) >= 2) and (P[1] = '\') and (P[2] = '\'));
  {$ELSE}
  Result := (Length(P) >= 1) and (P[1] = '/');
  {$ENDIF}
end;

function CandidatePaths: TStringArray;
var
  exeDir: string;
begin
  exeDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  {$IFDEF DARWIN}
  // Jamais /usr/lib/libcrypto.dylib: Apple le fait planter expres au chargement.
  Result := [
    exeDir + '../Frameworks/libcrypto.3.dylib',
    exeDir + 'libcrypto.3.dylib',
    '/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib',
    '/usr/local/opt/openssl@3/lib/libcrypto.3.dylib'
  ];
  {$ENDIF}
  {$IFDEF LINUX}
  Result := [
    exeDir + 'lib/libcrypto.so.3',
    exeDir + 'libcrypto.so.3',
    '/usr/lib/x86_64-linux-gnu/libcrypto.so.3',
    '/usr/lib/aarch64-linux-gnu/libcrypto.so.3',
    '/usr/lib64/libcrypto.so.3',
    '/usr/lib/libcrypto.so.3'
  ];
  {$ENDIF}
  {$IFDEF WINDOWS}
  Result := [exeDir + 'libcrypto-3-x64.dll'];
  {$ENDIF}
end;

function MustSym(const AName: string): Pointer;
begin
  Result := GetProcAddress(GLib, AName);
  if Result = nil then
    raise ELibcryptoError.CreateFmt('libcrypto: missing symbol: %s', [AName]);
end;

procedure LibcryptoEnsureLoaded;
var
  p: string;
begin
  if GReady then Exit;
  EnterCriticalSection(GInitLock);
  try
    if GReady then Exit;
    if GLib = NilHandle then
      for p in CandidatePaths do
        if AbsCandidate(p) and FileExists(p) then
        begin
          GLib := LoadLibrary(p);
          if GLib <> NilHandle then Break;
        end;
    if GLib = NilHandle then
      raise ELibcryptoError.Create(
        'OpenSSL 3 (libcrypto) not found in the expected locations');
    Pointer(OpenSSL_version_num) := MustSym('OpenSSL_version_num');
    // 0xMNN00PP0L: la 3.0 est la premiere a connaitre ces appels
    if (OpenSSL_version_num() shr 28) < 3 then
      raise ELibcryptoError.Create('OpenSSL 3 or newer is required');
    Pointer(EVP_PKEY_CTX_new_from_name) := MustSym('EVP_PKEY_CTX_new_from_name');
    Pointer(EVP_PKEY_CTX_free) := MustSym('EVP_PKEY_CTX_free');
    Pointer(EVP_PKEY_keygen_init) := MustSym('EVP_PKEY_keygen_init');
    Pointer(EVP_PKEY_CTX_set_group_name) :=
      MustSym('EVP_PKEY_CTX_set_group_name');
    Pointer(EVP_PKEY_generate) := MustSym('EVP_PKEY_generate');
    Pointer(EVP_PKEY_free) := MustSym('EVP_PKEY_free');
    Pointer(EVP_PKEY_get_octet_string_param) :=
      MustSym('EVP_PKEY_get_octet_string_param');
    Pointer(EVP_PKEY_get_bn_param) := MustSym('EVP_PKEY_get_bn_param');
    Pointer(BN_bn2binpad) := MustSym('BN_bn2binpad');
    Pointer(BN_clear_free) := MustSym('BN_clear_free');
    GReady := True;
  finally
    LeaveCriticalSection(GInitLock);
  end;
end;

initialization
  InitCriticalSection(GInitLock);

finalization
  // pas d'UnloadLibrary: libssh2 tient le meme libcrypto
  DoneCriticalSection(GInitLock);

end.
