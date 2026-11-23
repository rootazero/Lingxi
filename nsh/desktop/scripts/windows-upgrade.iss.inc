type
  TLingxiInstallMode = (limFresh, limUpgradeDesktop, limUpgradeTsf);

var
  LingxiInstallMode: TLingxiInstallMode;
  LingxiUpgradeActive, LingxiUpgradeFailed: Boolean;
  LingxiUpgradeRoot: String;

function LingxiFreshInstall(): Boolean;
begin
  Result := LingxiInstallMode = limFresh;
end;

function LingxiMayLaunch(): Boolean;
begin
  Result := not LingxiUpgradeFailed;
end;

function LingxiScope(): String;
begin
  if IsAdminInstallMode then Result := 'machine' else Result := 'user';
end;

function LingxiClassifyInstall(var Mode: TLingxiInstallMode): String;
var
  Args: String;
  ExitCode: Integer;
begin
  Result := 'Setup could not verify ownership of the existing Lingxi installation. No files were changed.';
  ExtractTemporaryFile('lingxi-install-state.ps1');
  Args := '-NoProfile -NonInteractive -File ' + AddQuotes(ExpandConstant('{tmp}\lingxi-install-state.ps1')) +
    ' -Scope ' + LingxiScope() + ' -InstallRoot ' + AddQuotes(WizardDirValue) +
    ' -AppId "{#LingxiAppId}" -Clsid {#LingxiClsidId} -Profile {#LingxiProfileId}';
#ifdef LingxiWithTsf
  Args := Args + ' -WithTsf';
#endif
  if not ExecAndLogOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), Args, '', SW_HIDE,
    ewWaitUntilTerminated, ExitCode, nil) then Exit;
  Log(Format('Lingxi installation state: %d', [ExitCode]));
  case ExitCode of
    10: Mode := limFresh;
    11: Mode := limUpgradeDesktop;
    12: Mode := limUpgradeTsf;
    20: begin
      Result := 'Lingxi is already installed for a different scope. Restart Setup and choose the existing installation scope.';
      Exit;
    end;
  else
    Exit;
  end;
  Result := '';
end;

function LingxiRunUpgradePhase(Operation: String): Integer;
var
  Args: String;
  ExitCode: Integer;
begin
  Args := '-NoProfile -NonInteractive -File ' + AddQuotes(ExpandConstant('{tmp}\lingxi-upgrade-files.ps1')) +
    ' -Scope ' + LingxiScope() + ' -InstallRoot ' + AddQuotes(LingxiUpgradeRoot) +
    ' -AppId "{#LingxiAppId}" -Manifest ' + AddQuotes(ExpandConstant('{tmp}\lingxi-install-manifest.json')) +
    ' -MachineDirectory "{#LingxiAdminDirectory}"';
#ifdef LingxiWithTsf
  Args := Args + ' -WithTsf';
#endif
  Args := Args + ' -Operation ' + Operation;
  Result := 32;
  if ExecAndLogOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), Args, '', SW_HIDE,
    ewWaitUntilTerminated, ExitCode, nil) then Result := ExitCode;
  Log(Format('Lingxi upgrade phase %s: %d', [Operation, Result]));
end;

function LingxiRecoveryMessage(): String;
begin
  Result := 'A previous upgrade could not be finalized or restored. Do not uninstall or retry yet. ' +
    'The recovery files are at ' + LingxiUpgradeRoot + '.lingxi-upgrade-recovery. See the setup log.';
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  LingxiUpgradeRoot := WizardDirValue;
  if DirExists(LingxiUpgradeRoot + '.lingxi-upgrade-recovery') or FileExists(LingxiUpgradeRoot + '.lingxi-upgrade-recovery') then
  begin
    Result := LingxiRecoveryMessage();
    Exit;
  end;
  Result := LingxiClassifyInstall(LingxiInstallMode);
  if Result <> '' then Exit;
#ifdef LingxiWithTsf
  Result := LingxiPrepareTsf();
  if Result <> '' then Exit;
#endif
  if LingxiFreshInstall() then Exit;
  ExtractTemporaryFile('lingxi-upgrade-files.ps1');
  ExtractTemporaryFile('lingxi-install-manifest.json');
  case LingxiRunUpgradePhase('begin') of
    0: LingxiUpgradeActive := True;
    30: Result := 'Lingxi files are in use. Exit Lingxi, switch to another keyboard, and close the apps that used Lingxi. Then run Setup again.';
    31: Result := LingxiRecoveryMessage();
  else
    Result := 'Setup could not prepare a safe upgrade. No installed files were changed. See the setup log.';
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then Exit;
  try
    if LingxiUpgradeActive and (LingxiRunUpgradePhase('verify') <> 0) then
      RaiseException('Lingxi was not completely updated. Setup will try to restore the previous installation.');
#ifdef LingxiWithTsf
    if IsAdminInstallMode and (LingxiInstallMode <> limUpgradeTsf) then LingxiInstallTsf();
#endif
    if LingxiUpgradeActive then
    begin
      { The payload and registration are already live. A cleanup failure must not undo them. }
      LingxiUpgradeActive := False;
      if LingxiRunUpgradePhase('commit') <> 0 then
        RaiseException(LingxiRecoveryMessage());
    end;
  except
    LingxiUpgradeFailed := True;
    RaiseException(GetExceptionMessage);
  end;
end;

procedure DeinitializeSetup();
begin
  if not LingxiUpgradeActive then Exit;
#ifdef LingxiWithTsf
  if LingxiTsfRollbackIncomplete then
  begin
    SuppressibleMsgBox(LingxiRecoveryMessage(), mbError, MB_OK, IDOK);
    Exit;
  end;
#endif
  if LingxiRunUpgradePhase('restore') <> 0 then
    SuppressibleMsgBox(LingxiRecoveryMessage(), mbError, MB_OK, IDOK)
  else
    Log('Lingxi previous installation restored and verified.');
end;

function GetCustomSetupExitCode(): Integer;
begin
  if LingxiUpgradeFailed then Result := 40 else Result := 0;
end;
