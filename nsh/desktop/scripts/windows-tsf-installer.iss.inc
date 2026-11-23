const
  LingxiClsid = 'Software\Classes\CLSID\{#LingxiClsidId}';
  LingxiTip = 'Software\Microsoft\CTF\TIP\{#LingxiClsidId}';

var
  LingxiTsfRollbackIncomplete: Boolean;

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
    else if not LingxiVerifyPayload() then
      Result := 'Windows does not trust the Lingxi keyboard signature, or could not verify it. No application files were changed. See the installation instructions.';
  end;
end;

procedure LingxiInstallTsf();
var
  DllPath: String;
  Registered, MayHaveAdded: Boolean;
begin
  DllPath := ExpandConstant('{app}\tsf\lingxi_windows_tsf.dll');
  Registered := False;
  MayHaveAdded := False;
  try
    if RegKeyExists(HKLM64, LingxiClsid) or RegKeyExists(HKLM64, LingxiTip) then
      RaiseException('A Lingxi registration already exists.');
    if not RegWriteStringValue(HKLM64, LingxiClsid + '\InprocServer32', '', DllPath) then
      RaiseException('Could not register the Lingxi COM class.');
    try
      if not RegWriteStringValue(HKLM64, LingxiClsid + '\InprocServer32', 'ThreadingModel', 'Apartment') or
        not LingxiAccount('remember', False) or not LingxiAccount('check', True) then
        RaiseException('Cannot establish the initiating account, signed files, or Simplified Chinese language entry.');
      Registered := LingxiProfiles('install "' + DllPath + '"');
      if not Registered then RaiseException('Windows could not register the Lingxi keyboard.');
      MayHaveAdded := True;
      if not LingxiAccount('add', True) then RaiseException('Windows could not add the Lingxi keyboard to the initiating account.');
    except
      if MayHaveAdded and not LingxiAccount('remove', True) then
        LingxiTsfRollbackIncomplete := True;
      if not LingxiTsfRollbackIncomplete and (Registered or RegKeyExists(HKLM64, LingxiTip)) then
        LingxiTsfRollbackIncomplete := not LingxiProfiles('remove');
      if not LingxiTsfRollbackIncomplete then
        LingxiTsfRollbackIncomplete := not RegDeleteKeyIncludingSubkeys(HKLM64, LingxiClsid);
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
var
  RegisteredDll: String;
begin
  Result := IsAdminInstallMode and
    RegQueryStringValue(HKLM64, LingxiClsid + '\InprocServer32', '', RegisteredDll) and
    (CompareText(RegisteredDll, ExpandConstant('{app}\tsf\lingxi_windows_tsf.dll')) = 0);
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  if not IsAdminInstallMode or not RegKeyExists(HKLM64, LingxiClsid) then Exit;
  Result := LingxiOwnsRegistration() and LingxiAccount('can-remove', False);
  if not Result then
    SuppressibleMsgBox('Lingxi could not remove the system keyboard. Sign in as the account that installed it, switch to another keyboard, and close applications using Lingxi before retrying.', mbError, MB_OK, IDOK);
end;

procedure LingxiRemoveKeyboard();
begin
  if not IsAdminInstallMode or not RegKeyExists(HKLM64, LingxiClsid) then Exit;
  if not LingxiOwnsRegistration() or not LingxiAccount('remove', False) or not LingxiProfiles('remove') or
    not RegDeleteKeyIncludingSubkeys(HKLM64, LingxiClsid) then
    RaiseException('Could not remove the Lingxi keyboard. No application files should be removed until cleanup succeeds.');
end;
