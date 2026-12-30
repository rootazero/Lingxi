const
  LingxiUninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#LingxiAppId}_is1';
  LingxiClsid = 'Software\Classes\CLSID\{#LingxiClsidId}';
  LingxiTip = 'Software\Microsoft\CTF\TIP\{#LingxiClsidId}';

type
  TLingxiGuid = record
    Data1: Cardinal;
    Data2, Data3: Word;
    Data4: array[0..7] of Byte;
  end;

var
  LingxiTsfRollbackIncomplete, LingxiUnregisteredCleanup: Boolean;
  LingxiTsfGeneration: String;
  LingxiMaintenanceLock: THandle;

function LingxiCreateMutex(Attributes: Integer; InitialOwner: Boolean; Name: String): THandle;
  external 'CreateMutexW@kernel32.dll stdcall';
function LingxiWaitForMutex(Handle: THandle; Milliseconds: Cardinal): Cardinal;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function LingxiCloseHandle(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function LingxiLockMaintenance(): Boolean;
var
  WaitResult: Cardinal;
begin
  Result := True;
  if LingxiMaintenanceLock <> 0 then Exit;
  LingxiMaintenanceLock := LingxiCreateMutex(0, False, 'Global\{#LingxiAppId}.tsf-maintenance');
  Result := False;
  if LingxiMaintenanceLock = 0 then Exit;
  WaitResult := LingxiWaitForMutex(LingxiMaintenanceLock, 10000);
  Result := (WaitResult = 0) or (WaitResult = 128);
  if not Result then
  begin
    LingxiCloseHandle(LingxiMaintenanceLock);
    LingxiMaintenanceLock := 0;
  end;
end;

function LingxiCreateGuid(var Value: TLingxiGuid): Integer;
  external 'CoCreateGuid@ole32.dll stdcall';

function LingxiTsfDirectory(Param: String): String;
begin
  Result := ExpandConstant('{app}\tsf\versions\') + LingxiTsfGeneration;
end;

function LingxiGenerateTsfDestination(): Boolean;
var
  Value: TLingxiGuid;
  I: Integer;
  Destination: String;
begin
  Result := False;
  if LingxiCreateGuid(Value) <> 0 then Exit;
  LingxiTsfGeneration := Lowercase(Format('%.8x%.4x%.4x', [Value.Data1, Value.Data2, Value.Data3]));
  for I := 0 to 7 do
    LingxiTsfGeneration := LingxiTsfGeneration + Lowercase(Format('%.2x', [Value.Data4[I]]));
  Destination := WizardDirValue + '\tsf\versions\' + LingxiTsfGeneration;
  Result := (Length(LingxiTsfGeneration) = 32) and not DirExists(Destination) and not FileExists(Destination);
end;

function LingxiAccount(Operation: String; OriginalUser: Boolean): Boolean;
var
  Args, PowerShell: String;
  ExitCode: Integer;
begin
  PowerShell := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  Args := '-NoProfile -NonInteractive -File "' + ExpandConstant('{app}\tsf\windows-tsf-account.ps1') + '" -Operation ' + Operation;
  if OriginalUser then
    Result := ExecAsOriginalUser(PowerShell, Args, '', SW_HIDE, ewWaitUntilTerminated, ExitCode)
  else
    Result := Exec(PowerShell, Args, '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
  Result := Result and (ExitCode = 0);
end;

function LingxiProfiles(Args: String): Boolean;
var
  ExitCode: Integer;
begin
  Result := Exec(ExpandConstant('{app}\tsf\lingxi-tsf-register.exe'), Args, '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
  if not Result then
    Log(Format('Lingxi TSF helper could not start (Win32 %d).', [ExitCode]))
  else if ExitCode <> 0 then
    Log(Format('Lingxi TSF helper failed (HRESULT 0x%.8x).', [ExitCode]));
  Result := Result and (ExitCode = 0);
end;

function LingxiVerifyPayload(): Boolean;
var
  PowerShell, Args: String;
  ExitCode: Integer;
begin
  ExtractTemporaryFile('preflight-lingxi_windows_tsf.dll');
  ExtractTemporaryFile('preflight-lingxi-tsf-register.exe');
  ExtractTemporaryFile('preflight-windows-tsf-account.ps1');
  PowerShell := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  Args := '-NoProfile -NonInteractive -File "' + ExpandConstant('{tmp}\preflight-windows-tsf-account.ps1') + '" -Operation verify-payload';
  Result := Exec(PowerShell, Args, '', SW_HIDE, ewWaitUntilTerminated, ExitCode) and (ExitCode = 0);
end;

function LingxiPrepareTsf(): String;
var
  Version: TWindowsVersion;
begin
  GetWindowsVersionEx(Version);
  Result := '';
  if IsAdminInstallMode then
  begin
    if (not IsX64) or (Version.Build < 22000) then
      Result := 'The Lingxi system keyboard requires x64 Windows 11.'
    else if not DirExists(ExpandConstant('{autopf}')) or
      (CompareText(WizardDirValue, ExpandConstant('{autopf}\{#LingxiAdminDirectory}')) <> 0) then
      Result := 'Install the Lingxi system keyboard in its default Program Files directory.'
    else if not LingxiGenerateTsfDestination() then
      Result := 'Setup could not reserve a new Lingxi DLL generation.'
    else if not LingxiVerifyPayload() then
      Result := 'Windows does not trust the Lingxi keyboard signature, or could not verify it. No application files were changed. See the installation instructions.';
  end;
end;

procedure LingxiRecordTsfGeneration();
var
  Stored: String;
begin
  if not RegKeyExists(HKLM64, LingxiUninstallKey) or
    not RegWriteStringValue(HKLM64, LingxiUninstallKey, 'LingxiTsfGeneration', LingxiTsfGeneration) or
    not RegQueryStringValue(HKLM64, LingxiUninstallKey, 'LingxiTsfGeneration', Stored) or
    (Stored <> LingxiTsfGeneration) then
    RaiseException('Could not record the installed Lingxi keyboard DLL.');
end;

procedure LingxiRollbackTsf(Registered, MayHaveAdded: Boolean);
begin
  LingxiTsfRollbackIncomplete := True;
  if MayHaveAdded and not LingxiAccount('remove', True) then Exit;
  if (Registered or RegKeyExists(HKLM64, LingxiTip)) and not LingxiProfiles('remove') then Exit;
  LingxiTsfRollbackIncomplete := not RegDeleteKeyIncludingSubkeys(HKLM64, LingxiClsid);
end;

procedure LingxiInstallTsf();
var
  DllPath: String;
  Registered, MayHaveAdded: Boolean;
begin
  DllPath := LingxiTsfDirectory('') + '\lingxi_windows_tsf.dll';
  Registered := False;
  MayHaveAdded := False;
  try
    if GetSHA256OfFile(DllPath) <> GetSHA256OfFile(ExpandConstant('{tmp}\preflight-lingxi_windows_tsf.dll')) then
      RaiseException('Installed Lingxi DLL does not match the verified payload.');
    if RegKeyExists(HKLM64, LingxiClsid) or RegKeyExists(HKLM64, LingxiTip) then
      RaiseException('A Lingxi registration already exists.');
    if not RegWriteStringValue(HKLM64, LingxiClsid + '\InprocServer32', '', DllPath) then
      RaiseException('Could not register the Lingxi COM class.');
    try
      if not RegWriteStringValue(HKLM64, LingxiClsid + '\InprocServer32', 'ThreadingModel', 'Apartment') or
        not LingxiAccount('remember', False) or not LingxiAccount('check', True) then
        RaiseException('Cannot establish the initiating account, signed files, or Simplified Chinese language entry.');
      Registered := LingxiProfiles('install ' + AddQuotes(ExpandConstant('{app}\lingxi.exe')));
      if not Registered then RaiseException('Windows could not register the Lingxi keyboard.');
      MayHaveAdded := True;
      if not LingxiAccount('add', True) then RaiseException('Windows could not add the Lingxi keyboard to the initiating account.');
    except
      LingxiRollbackTsf(Registered, MayHaveAdded);
      if LingxiTsfRollbackIncomplete then
        RaiseException('Could not roll back the Lingxi profile. Do not delete the installed files.');
      RaiseException(GetExceptionMessage);
    end;
  except
    Log(GetExceptionMessage);
    RaiseException(GetExceptionMessage);
  end;
end;

function LingxiOwnsRegistration(): Boolean;
begin
  Result := IsAdminInstallMode and LingxiAccount('owns-registration', False);
end;

function InitializeUninstall(): Boolean;
var
  Recovery: String;
begin
  Result := False;
  if IsAdminInstallMode and not LingxiLockMaintenance() then
  begin
    SuppressibleMsgBox('Lingxi keyboard maintenance is in progress. Please retry uninstall.', mbError, MB_OK, IDOK);
    Exit;
  end;
  Recovery := ExpandConstant('{app}') + '.lingxi-upgrade-recovery';
  if DirExists(Recovery) or FileExists(Recovery) then
  begin
    SuppressibleMsgBox('An incomplete Lingxi upgrade needs recovery. Keep the recovery files and setup log. Do not uninstall yet: ' + Recovery, mbError, MB_OK, IDOK);
    Exit;
  end;
  Result := True;
  if not IsAdminInstallMode then Exit;
  if not RegKeyExists(HKLM64, LingxiClsid) and not RegKeyExists(HKLM64, LingxiTip) then Exit;
  Result := LingxiOwnsRegistration() and LingxiAccount('can-remove', False);
  if not Result then
    SuppressibleMsgBox('Lingxi could not verify ownership of the system keyboard. Sign in as the account that installed it before retrying.', mbError, MB_OK, IDOK);
end;

procedure LingxiRemoveKeyboard();
var
  DllPath, Args: String;
  ExitCode: Integer;
  Unregistered: Boolean;
begin
  if not IsAdminInstallMode then Exit;
  Unregistered := not RegKeyExists(HKLM64, LingxiClsid) and not RegKeyExists(HKLM64, LingxiTip);
  Args := '-NoProfile -NonInteractive -File ' + AddQuotes(ExpandConstant('{app}\tsf\windows-tsf-retirement.ps1')) +
    ' -Operation retire -Uninstall -AppId "{#LingxiAppId}" -InstallRoot ' + AddQuotes(ExpandConstant('{app}')) +
    ' -Clsid {#LingxiClsidId} -Profile {#LingxiProfileId}';
  if Unregistered then
    Args := Args + ' -Unregistered'
  else
  begin
    if not LingxiOwnsRegistration() or not RegQueryStringValue(HKLM64, LingxiClsid + '\InprocServer32', '', DllPath) then
      RaiseException('Could not prove ownership of the Lingxi keyboard.');
    Args := Args + ' -Dll ' + AddQuotes(DllPath);
  end;
  if not ExecAndLogOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), Args, '', SW_HIDE,
    ewWaitUntilTerminated, ExitCode, nil) then
    RaiseException('Could not start Lingxi keyboard cleanup. Uninstall was stopped.');
  if Unregistered and (ExitCode = 34) then
  begin
    Log('Unverified Lingxi DLL retained. Continuing desktop uninstall. Reinstall may return 21.');
    Exit;
  end;
  if ExitCode <> 0 then
    RaiseException('Could not arrange safe cleanup of the Lingxi keyboard DLL. Uninstall was stopped.');
  if Unregistered then
  begin
    LingxiUnregisteredCleanup := True;
    Exit;
  end;
  if not LingxiAccount('remove', False) or not LingxiProfiles('remove') or
    not RegDeleteKeyIncludingSubkeys(HKLM64, LingxiClsid) then
    RaiseException('Could not remove the Lingxi keyboard. No application files should be removed until cleanup succeeds.');
end;
