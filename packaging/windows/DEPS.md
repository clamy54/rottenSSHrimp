# Dépendances natives Windows

Les chargeurs (`bindings/*`) attendent chaque DLL **à côté de l'exécutable**
(chemin absolu construit sur `ParamStr(0)`, jamais de recherche
`PATH`/répertoire courant). Pour le développement : à la racine du dépôt, à
côté de `rottensshrimp.exe`. Les DLL **sont versionnées** (éviter de les
reprovisionner/recompiler à chaque clone) ; ce fichier consigne provenance et
empreintes.

## Contrôle d'intégrité

`scripts/check-win-deps.sh` confronte chaque empreinte consignée ici aux DLL
effectivement versionnées. Toute DLL suivie doit avoir son empreinte ici et
toute empreinte doit correspondre au fichier suivi. Un document de provenance
aux empreintes fausses ne prouve plus rien : il continue simplement à
*ressembler* à une preuve, ce qui est strictement pire que son absence.
Constat de revue du 2026-07-30 : 9 empreintes sur 11 étaient périmées après un
re-provisioning que personne n'avait répercuté ici. À lancer en CI et à chaque
re-provisioning, parce que la mémoire humaine a déjà été essayée.

## Provisionnées (2026-07-21 ; FreeRDP re-provisionné 2026-07-30, 2026-09-09, 2026-10-25, 2026-11-18 et 2026-12-07 ; OpenSSL et SQLite 2026-10-27 ; zlib 1.4 2026-11-18 ; OpenSSL 3.5 LTS et libcbor 0.15 2026-12-07)

### sqlite3.dll : SQLite 3.54.1 (x64)

- Source : https://www.sqlite.org/2026/sqlite-dll-win-x64-3540100.zip
- SHA3-256 de l'archive (publiée sur sqlite.org, vérifiée) :
  `c2d09c8babb9399277055c057c97a53f1ffd7c5f11d0c1f2118ffdfa39f2daa4`
- SHA-256 de l'archive : `f436f53ad8f965af43f3817b42c99c0689e6787f6b7ace208fe38dab7ffc4971`
- La 3.54 abandonne Windows XP et ses cousins : sans effet ici, l'application
  exige déjà bien plus récent.
- SHA-256 de `sqlite3.dll` : `4b59d3cded9dc1608544160f3b4b10ac974c6ac0d6ffc23064e5f4c8dbd05aea`

### libsodium.dll : libsodium 1.0.22 stable (x64, MSVC v143, dynamic Release)

- Source : https://download.libsodium.org/libsodium/releases/libsodium-1.0.22-stable-msvc.zip
  (DLL extraite de `libsodium/x64/Release/v143/dynamic/`)
- SHA-256 de l'archive : `d0a945a6ac8f6b60e47e1d9778b99b0beb6e0817602ef53543defbd39c108e7f`
- SHA-256 de `libsodium.dll` : `c636ec98e72d67466ef314cf4d09b720b33769e3d52ab036e102fa25a6a13142`
- Le `.minisig` officiel accompagne l'archive ; vérification minisign à
  intégrer quand l'outil sera disponible sur la machine de build (clé
  publique libsodium : `RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3`).

### libssh2.dll (+ libcrypto-3-x64.dll + libz.dll) : libssh2 1.11.1, backend OpenSSL

Trois DLL à poser ensemble à côté de l'exe : `libssh2.dll`, sa dépendance
crypto `libcrypto-3-x64.dll` (OpenSSL 3.5.10 LTS) et `libz.dll` (zlib 1.4).

- Construites via **vcpkg** (2026-07-22, reconstruite le 2026-11-18 pour zlib
  1.4, puis le 2026-12-07 contre OpenSSL 3.5.10) : `libssh2[core,openssl,zlib]:x64-windows@1.11.1#3`, désormais dans le
  même manifeste que FreeRDP (baseline `c1d80d9cb071c3f4a98c67c1196b137cc5b72918`).
- **Backend OpenSSL, PAS WinCNG.** Un premier build WinCNG (sans dépendance
  externe) échouait la négociation de kex avec des serveurs OpenSSH durcis :
  WinCNG n'offre pas les échanges Diffie-Hellman `group14/16/18-sha2` ni
  `group-exchange-sha256` que ces serveurs exigent (« no matching key exchange
  method found » côté serveur). OpenSSL couvre tout l'éventail, c'est le
  backend qu'utilisait déjà la version macOS. Ne pas revenir à WinCNG.
- SHA-256 des DLL versionnées (builds vcpkg non reproductibles au bit près :
  l'empreinte fait foi pour le FICHIER SUIVI, contrôlée par
  `scripts/check-win-deps.sh`). `libcrypto-3-x64.dll` et `libz.dll` sortent
  du même build que FreeRDP : un seul OpenSSL, une seule zlib pour toutes les
  DLL. Une montée d'OpenSSL 3.x ne demande pas de reconstruire libssh2 (ABI
  stable) ; une descente de branche (3.6 vers 3.5), si : un binaire bâti
  sur les en-têtes 3.6 peut réclamer des symboles que la 3.5 n'a pas. Une
  montée de zlib aussi, dès que le nom de la DLL change :
  - `libssh2.dll` : `1b0a8c534b76b635238efb1b3b3a0bc36bf3f64410510567436ef799aa898787`
  - `libcrypto-3-x64.dll` : `41e150794540d3f041d235e12dfda09134f1cac2a8cb24df3a58de26ea8ce4e2`
  - `libz.dll` : `fd5b3c43925fd323119824c76fbab28dc78e3ddb0ea2a2bc41cdaa5d261c39aa`
- Dépend aussi de `VCRUNTIME140.dll` : livrée ici même, voir sa section plus
  bas (l'UCRT, elle, fait partie de Windows).
- À terme : `bindings/libssh2` documente déjà `<exeDir>\libssh2.dll` ; les deux
  autres DLL se chargent par dépendance depuis le même dossier. Script de
  provisioning vcpkg versionné à ajouter.

### FreeRDP 3 : freerdp3.dll + freerdp-client3.dll + winpr3.dll (+ deps)

Le binding charge `freerdp3.dll`, `freerdp-client3.dll`, `winpr3.dll` depuis
exeDir (major 3). DLL à poser ensemble :

- `freerdp3.dll`, `freerdp-client3.dll`, `winpr3.dll` (FreeRDP **3.34.2**,
  re-provisioning sécurité 2026-12-07 : environ 45 avis corrigés en 3.34.0,
  dont un débordement de tas dans `credssp_auth_encrypt` déclenchable par le
  serveur, un pointeur nul dans `patblt`/`polygon` et deux failles du
  transfert de fichiers par presse-papiers (longueur d'une
  `FILECONTENTS_RESPONSE`, décalage hors limites), fonction livrée en 3.1.
  Les 3.34.1 et 3.34.2 corrigent les régressions de la 3.34.0. Le
  2026-11-18, la 3.33.1 : une vingtaine d'avis entre 3.33.0 et 3.33.1 ; la
  3.33.0 ajoutait beaucoup, la 3.33.1 en corrigeait les régressions, d'où
  le saut direct. Le 2026-10-25, la 3.31.1 en retard de trois
  versions, environ 70 avis corrigés entre 3.32.0 et 3.32.2, dont une
  majorité contre des messages de serveur piégés, c'est-à-dire notre côté
  du câble. La 3.32.0 seule est à éviter : elle rejetait les PDU de canal
  statique fragmentés et cassait le copier-coller des gros contenus. Le
  2026-09-09, la 3.30.0 livrée jusque-là était
  exposée, côté client, à un débordement de tas sur le jeton de redirection
  d'une réponse de négociation (GHSA-r9pv-ffph-6gg6, un serveur qui redirige
  choisit la taille) et à un déréférencement nul dans `gdi_surface_bits`
  sur une commande NSCodec (GHSA-ffjr-p229-hpch), tous deux corrigés en
  3.31.0, qui ferme en tout une vingtaine d'avis. Le 2026-07-30, la 3.26.0
  était déjà partie pour deux débordements de tas dans le client TS Gateway,
  GHSA-9gxm-3mf5-f5cx et GHSA-7rp4-66mc-j9vx, corrigés en 3.27.0. La
  bibliothèque qui parle au serveur est celle qui se met à jour le plus
  souvent ; c'est attendu.)
- `cjson.dll` (dépendance de winpr3, 1.7.19)
- `libssl-3-x64.dll` + `libcrypto-3-x64.dll` (OpenSSL 3.5.10 LTS, **le même
  libcrypto que libssh2**, un seul OpenSSL cohérent)
- `legacy.dll`, **provider OpenSSL « legacy »**, INDISPENSABLE à NLA :
  l'authentification RDP passe par NTLM, qui exige MD4 + RC4, algorithmes
  hérités qu'OpenSSL 3.x ne fournit QUE via ce module séparé. Le fichier dont
  le nom annonce que plus personne ne devrait s'en servir est donc requis pour
  ouvrir une session Windows en 2026 ; le supprimer par souci de propreté est
  une erreur que l'on ne commet qu'une fois. Sans lui :
  « OpenSSL LEGACY provider failed to load » → NTLM indisponible →
  `ERRCONNECT_LOGON_FAILURE` → écran noir + déconnexion. Le code pose
  `OPENSSL_MODULES` sur le dossier de l'exe (`uRdpTransport`) pour qu'OpenSSL
  l'y trouve après relocalisation des DLL.
- `libz.dll` (zlib 1.4, partagée avec libssh2)
- `rssh_rdp_shim.dll`, **l'oracle de disposition mémoire**
  (`bindings/freerdp/shim/rssh_rdp_shim.c`, ABI 6), compilé MSVC contre les
  en-têtes du build vcpkg 3.34.2. Ne lie PAS FreeRDP (importe uniquement
  kernel32) ; le binding le charge depuis exeDir et l'écarte de lui-même si
  sa version bâtie (3.34) ne correspond pas à la DLL chargée. À
  **reconstruire à chaque re-provisioning FreeRDP** (voir ci-dessous),
  sinon il se désactive et l'application retombe sur les offsets en dur.

- Construits via **vcpkg** (2026-12-07) : `freerdp[client]:x64-windows@3.34.2`,
  baseline `c1d80d9cb071c3f4a98c67c1196b137cc5b72918`, outil vcpkg
  `2026-07-27`, la même recette que le 2026-07-30 : le port `freerdp` du
  registre vcpkg est resté à **3.26.0**, même à la baseline la plus
  récente, c'est-à-dire que « prendre la dernière version de vcpkg » livre
  encore une bibliothèque vulnérable à deux débordements de tas corrigés
  depuis la 3.27.0. Les versions suivantes se construisent donc via un
  **overlay port** local : copie de `ports/freerdp`, version passée à
  3.34.2, SHA512 du tarball GitHub recalculé localement
  (`301b4738551ca2d4cfd04a4d6c4490c7e571550fcce763d1631f25b15a45e830e9b3a48242ffb8f6d12994c2241f20e9b5bb1f6d442b5bd875bda8d6669456fd` ;
  3.33.1 : `639698e02bebdbd6cf59e0fe7eae3bf80ded3915d3d364e0cbdd681cbb4e1b8760347911317980241adb865691513eeb9be0d2ac5c5dc16c0ccaee55c0d412a5` ;
  3.32.2 : `2f036908fc96650fcec0810c05cf7fbad08f7c47a27aa7951b25e4bc1f390eb47223eaeaf622715bf2df6bd056e7f245502a3af57e606fd53d214c121a862a7e` ;
  3.31.1 : `f01cbcf5504fbc609d50205e772f95bbb915caea6e87ee8d7c1d9a18a0c0f477d5ff2cec489d6e57c841a8a32232ac51b6f5df24fc8f207654fd38e501c5996d` ;
  3.30.0 : `5559616755c3050077589c1000ea451b195cfb450c74d2278c6a09e0c2bfff718293dbc0041428c0a8e8ca321131daa14c92483f70bb5bed4482bb7962f1ef92`),
  feature `client` demandée explicitement (le port n'a pas de features par
  défaut), les 4 patches du port 3.26 s'appliquaient tels quels jusqu'à la
  3.31.1 ; en 3.32, `install-layout.patch` a dû être recalé (deux lignes
  `FREERDP_LIBEXEC_*` apparues dans le bloc qu'il modifie, effet inchangé),
  version recalée qui s'applique encore telle quelle en 3.34.2. Le
  vcpkg embarqué avec Visual Studio est inutilisable pour cela (base de
  versions figée, outil trop vieux pour le registre récent) : cloner
  `microsoft/vcpkg` et `bootstrap-vcpkg.bat`. Seules les trois DLL FreeRDP
  et le shim changent quand OpenSSL ne bouge pas : zlib et cJSON ressortent
  du build bit pour bit identiques aux fichiers versionnés, la baseline
  commune fait son travail.
- **OpenSSL 3.5.10 LTS** (2026-12-07) : la branche 3.6 n'est plus
  maintenue, la publication de sécurité du 2026-12-01 n'a pas eu de 3.6.6.
  OpenSSL ne suit plus que la 3.5 LTS (jusqu'en 2030), la 4.0 et la 4.1 ;
  la 4.x change le nom des DLL et l'ABI, donc retour sur la LTS, même nom de
  DLL. Overlay `overlay/openssl` gardé (patches du port 3.6, qui
  s'appliquent), version passée à 3.5.10, SHA512 du tarball GitHub
  `openssl-3.5.10` recalculé localement
  (`8da7ce9dee11935eec89ae914cc520d721559b9cf530bef6144b5c582c831464e82da33b6cfb0cbf54a3b4ce77f194a1c695a15b01f9095d5039c174ec38fa69`).
  FreeRDP, libssh2 et libfido2 reconstruits contre elle dans la même passe.
  Provider `legacy` revérifié : chargé, MD4 et RC4 disponibles. Au passage,
  la 3.5 est aussi le minimum pour ML-DSA.
- **OpenSSL 3.6.5** (2026-10-27, remplacée) : la baseline commune s'arrête à 3.6.3,
  à qui manquent deux versions de correctifs de sécurité (3.6.4 et 3.6.5,
  la plus grave classée High). Même méthode que FreeRDP : overlay port
  `overlay/openssl`, copie du port 3.6.3, version passée à 3.6.5, SHA512 du
  tarball GitHub `openssl-3.6.5` recalculé localement
  (`40f0b346a9a5cf4cb37f1ecebdc74750c39a95783710061bfac58964883b0831543ecee0aee9f747ea093781b13c58a543b0b935d222519e3cb19648d77a0276`).
  FreeRDP et libfido2 sont reconstruits contre lui dans la même passe ;
  libssh2, lié à l'ABI stable d'OpenSSL 3, ne l'est pas. Le provider
  `legacy` (MD4, RC4 pour NTLM) a été vérifié chargeable avant livraison.
- **zlib 1.4** (2026-11-18), overlay `overlay/zlib` repris tel quel du port
  vcpkg amont (commit `98d7375b`). Elle corrige une série de débordements
  (`inflateGetDictionary`, `inflateSync`, `inflatePrime`, gzip) et change le
  nom de la DLL MSVC : `z.dll` devient **`libz.dll`**. Toutes les DLL qui la
  tirent sont donc reconstruites dans la même passe (FreeRDP, libssh2,
  libfido2, puis vncclient à la main) ; l'installeur supprime l'ancienne
  `z.dll` d'une installation précédente.
- Offsets de la branche non-Darwin **revérifiés contre les en-têtes 3.34.2**
  (sonde `scripts/gen-rdp-offsets.c` compilée MSVC) : les 71 offsets, dont
  `BITMAP_OFF_HDC` = 296, sont identiques à la table de `uFreeRdpApi.pas` :
  aucun changement entre 3.26.0 et 3.34.2 sur x64 Windows.
- Taille du contexte : depuis la 3.32, le code client de FreeRDP vérifie que
  le contexte alloué contient un `rdpClientContext` (3064 octets en x64) et
  refuse sinon ses propres traitements, en le disant dans le journal à chaque
  ouverture. Le shim rend donc `sizeof(rdpClientContext)` et non plus
  `sizeof(rdpContext)` ; le pointeur de retour vers le transport est rangé
  après.
- SHA-256 des DLL versionnées (même régime que libssh2 ci-dessus) :
  - `freerdp3.dll` : `b95fbb3e2b6181557fb229e43d0f24efb6f63c1d4ef69fd40a8a8c661d9abfc1`
  - `freerdp-client3.dll` : `377d92a6d10355a3444cf58feda3b9b11e540cb126313454fca2b8df344566a6`
  - `winpr3.dll` : `4256e29b42ec7874b1070acc4b0ba90182c999010101f565804de818781951e8`
  - `cjson.dll` : `f0935a9585349819ea2b866bb7aa06d7ddee983df9b42c84098e0729d662d8ea`
  - `libssl-3-x64.dll` : `4fb6f6b2945eacd75a45dd53f4b8292833c178598629c3c5dfc42a8a65e33e57`
  - `legacy.dll` : `baaaa2d1d92066f619f8464e90a34c7af44bbb3c920a673fff1e4b73bd28a1d4`
  - `rssh_rdp_shim.dll` : `0e85c642f986d7306a10bdc7b42486f4f718af32a5a1d31482bdd412befcbc8b`
- Note portage : `WaitForMultipleObjects` est résolu depuis `kernel32.dll` sous
  Windows (API native), pas depuis winpr3 qui, contrairement à l'émulation
  WinPR d'Unix, ne la réexporte pas.

### FIDO2 : fido2.dll (+ cbor.dll)

Cles de securite materielles (`sk-ssh-ed25519@openssh.com`,
`sk-ecdsa-sha2-nistp256@openssh.com`). Chargee **a la demande** et jamais au
demarrage : sans elle l'application fonctionne, seuls les identifiants FIDO2
sont indisponibles, avec un message qui dit quoi installer.

- Construites via **vcpkg** (2026-09-02, reconstruites le 2026-12-07 contre
  OpenSSL 3.5.10 et libcbor 0.15.1) : `libfido2:x64-windows@1.17.0`,
  baseline `c1d80d9cb071c3f4a98c67c1196b137cc5b72918`, la MEME que FreeRDP.
- SHA-256 des DLL versionnées :
  - `fido2.dll` : `7acfbfa18b150a76dee2f8326a85575751e8c218cd9960f526f74f10fe9805ca`
  - `cbor.dll` : `57a96fd2ca384684643d4a94371cdf6ed35ba150584c69e43adf684e3f2dfd24`
- `cbor.dll` = libcbor 0.15.1 (MIT), via l'overlay `overlay/libcbor`
  (port vcpkg 0.14.0, version passée à 0.15.1, SHA512 du tarball GitHub
  `v0.15.1` recalculé localement :
  `64a16aa06dec73ee259316bea5a130357a26dc9a23f251af75bd3107fd585bcc742e1bf7af62e2d59f66a38fbfbc751d0f63bbba4a57395769a653595e1ce8bf`).
  Elle corrige une allocation démesurée sur entrée piégée et un
  use-after-free ; risque faible ici, les données viennent de Windows Hello,
  mais la 0.15 casse l'ABI, d'où libfido2 rebâtie dans la même passe. C'est
  la seule dépendance qui s'ajoute : fido2.dll
  se lie pour le reste à `libcrypto-3-x64.dll` et `libz.dll` **déjà livrées**,
  issues du même build. C'est tout l'intérêt de la baseline commune.

**Pourquoi pas les binaires officiels de Yubico.** L'archive
`libfido2-1.17.0-win.zip` publiée par Yubico est parfaitement redistribuable
(BSD-2), mais elle apporte QUATRE DLL : elle embarque son propre OpenSSL
(`crypto-56.dll`, dont les métadonnées ne portent même pas de numéro de
version) et son propre zlib (`zlib1.dll`). On se retrouverait avec deux OpenSSL
et deux zlib dans le même processus, donc deux surfaces à suivre a chaque CVE,
dont une opaque. Le build vcpkg en demande deux, et réutilise les nôtres.

- Dépend aussi de `VCRUNTIME140.dll`, déjà livrée (voir sa section).
- Sous Windows, l'accès HID direct exige les droits administrateur depuis la
  1903 : l'application n'utilise donc que le périphérique virtuel
  `windows://hello`, servi par l'API WebAuthn du système, qui présente
  elle-même la demande de geste et de PIN.

### vcruntime140.dll : runtime C de MSVC (déploiement *app-local*)

Douze des quatorze DLL livrées (toutes sauf `sqlite3.dll` et
`rssh_rdp_shim.dll`) importent `VCRUNTIME140.dll`. Elle **ne fait pas partie de
Windows** : sans elle, l'application ne démarre pas sur une machine où Visual
Studio n'a jamais été installé. Elle est donc livrée à côté de l'exécutable,
comme les autres.

- Source : `VC\Redist\MSVC\14.50.35710\x64\Microsoft.VC145.CRT\vcruntime140.dll`
  d'une installation Visual Studio (fichier de la liste *Distributable Code*,
  déploiement app-local prévu par Microsoft).
- Version : 14.50.35719.0, 123 472 octets.
- SHA-256 de `vcruntime140.dll` : `184146852727a9db4eea06178716bec3cdbb1015c911f6b0f915b184ad7775b2`
- Version **14.50** alors que les DLL sont bâties avec le toolset v143 : c'est
  le sens de compatibilité supporté (le CRT est binairement compatible depuis
  2015, un binaire v143 tourne sur un runtime plus récent), et c'est celui qui
  porte les correctifs de sécurité.
- Ne dépend que de l'UCRT système et de `kernel32` : la chaîne s'arrête là,
  rien d'autre à livrer.

**Ce que le reste de l'UCRT ne demande PAS.** Les `api-ms-win-crt-*.dll` qui
apparaissent dans les imports sont l'UCRT, **composant de Windows depuis la
10** (dans `System32`, via apiset) : rien à redistribuer. C'est ce qui permet
à `bindings/libvnc` d'importer `ucrtbase.dll` en dur. Aucune DLL livrée ne
demande `MSVCP140.dll` ni `VCRUNTIME140_1.dll` : pas de runtime C++ dans le
lot. Vérifiable par `dumpbin /dependents` sur les DLL de la racine.

**Rançon du app-local :** cette copie n'est plus mise à jour par Windows
Update. Une faille du CRT vit dans le paquet jusqu'à la release suivante ;
à reprovisionner comme les autres DLL, pas à oublier parce qu'elle est petite.

**Ne PAS « supprimer la dépendance » en passant les builds vcpkg en CRT
statique (`/MT`).** Chaque DLL aurait son propre tas, alors que
`bindings/libvnc` appelle `c_malloc`/`_msize` sur `ucrtbase.dll` en supposant
un tas partagé : `_msize` sur un pointeur venu d'un autre tas est un
comportement indéfini, et c'est précisément le contrôle de disposition mémoire
de `vncclient` qui se casserait.

### VNC : vncclient.dll (+ jpeg62.dll + libz.dll)

libvncclient 0.9.15 **vendorisée + patchée** (comme sous Unix : 9 patchs de
sécurité Tight/UltraZip/ZRLE/TRLE/presse-papiers, config figée zlib+JPEG, tout le reste OFF). Le binding charge
`vncclient.dll` depuis exeDir.

- Source épinglée : `third_party/libvnc/SHA256SUMS`
  (`62352c7795e231dfce044beb96156065a05a05c974e5de9e023d688d8ff675d7`), patchs
  dans `third_party/libvnc/patches/`.
- Build MSVC/CMake/Ninja (2026-07-22), `CMAKE_WINDOWS_EXPORT_ALL_SYMBOLS=ON`
  (MSVC n'exporte rien sans `__declspec`, la source LibVNC n'annote pas) ;
  zlib + libjpeg-turbo fournis via vcpkg. Lie l'UCRT (cohérent avec le
  `c_malloc`/`_msize` du binding liés à `ucrtbase.dll`).
- Dépendances à livrer avec : `libz.dll` (déjà présent), `jpeg62.dll` (libjpeg
  3.2.0, vcpkg).
- Reconstruite le 2026-11-18 contre zlib 1.4 (`libz.lib`), même source, mêmes
  patchs, même configuration : `rfbconfig.h` généré identique au build
  précédent, et les 45 offsets de `scripts/gen-vnc-offsets.c` identiques à la
  table Windows de `uLibVncApi`. Les en-têtes zlib et jpeg sont passés depuis
  des dossiers séparés : celui de vcpkg-jpeg contient encore la `zlib.h` 1.3.2.
- Reconstruite le 2026-12-28 avec six correctifs amont de plus (patchs 0004 à
  0009, dont le débordement de tas TRLE GHSA-rf6f-xrv2-9p7h), aucune version
  amont ne les contenant encore. Même recette : `rfbconfig.h` et les offsets
  sont identiques au build précédent.
- SHA-256 des DLL versionnées (même régime que libssh2 ci-dessus) :
  - `vncclient.dll` : `7dbf17b752b4c7ef7f6f982f0645db6dcca6ee09bc00861224364595ec7c41e1`
  - `jpeg62.dll` : `4a0b915d9d29be3b6c9f812f3b0c47e7347007292bf6f3b292841af2b9805e29`
- **Offsets `rfbClient` régénérés pour Windows** (LLP64 : `SOCKET sock` = 8 o
  vs int=4, padding différent) → bloc conditionnel `{$IFDEF WINDOWS}` dans
  `uLibVncApi`, regénéré via `scripts/gen-vnc-offsets.c` compilé contre les
  en-têtes du build (définir `WIN32`, inclure zlib/jpeg). Validés au chargement
  (`CheckStructLayout` + `_msize`) et par `TVncApiTests`.

## Provisioning reproductible

Les trois protocoles s'appuient sur des builds vcpkg : baseline
`82b6bc886d7b0f8342e34babc2e0b8943f79b0e1` (libssh2, libjpeg),
`c1d80d9cb071c3f4a98c67c1196b137cc5b72918` (FreeRDP 3.34.2 + OpenSSL 3.5.10/
zlib/libcbor/cjson, via overlay port : voir la section FreeRDP), ou, pour libvnc, sur la
source épinglée + patchs. Scripts de provisioning Windows versionnés à
ajouter (pendants de `build-libvnc.sh`). **Piège** : builder
libvnc/vcpkg depuis un chemin court (`D:\tmp\...`) : la limite Windows de
260 caractères casse sinon la génération CMake.

Contraintes : versions épinglées + hash avant usage,
architecture x64 vérifiée, `SetDefaultDllDirectories`/chemins absolus, DLL
transitives incluses, signature Authenticode du paquet final recommandée.
