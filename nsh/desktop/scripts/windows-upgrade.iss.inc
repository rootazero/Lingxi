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

#ifdef LingxiWithTsf
function LingxiGetFileAttributes(Path: String): Integer;
  external 'GetFileAttributesW@kernel32.dll stdcall';

function LingxiKeepDesktopShortcut(): Boolean;
var
  Shell, Shortcut: Variant;
begin
  Result := WizardIsTaskSelected('desktopicon');
  if Result or LingxiFreshInstall() or not FileExists(ExpandConstant('{autodesktop}\{#LingxiAdminDirectory}.lnk')) then Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(ExpandConstant('{autodesktop}\{#LingxiAdminDirectory}.lnk'));
    Result := CompareText(Shortcut.TargetPath, ExpandConstant('{app}\lingxi.exe')) = 0;
  except
    Log('Could not verify the previous Lingxi desktop shortcut.');
  end;
end;
#endif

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
  ExtractTemporaryFile('windows-tsf-paths.ps1');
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
    22: begin
      Result := 'This Setup does not include the Lingxi system keyboard that is installed on this computer, so it cannot upgrade it. ' +
        'No files were changed. Keep the installed version and use a Setup that includes the keyboard.';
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
  Args := Args + ' -WithTsf -Clsid {#LingxiClsidId} -Profile {#LingxiProfileId}';
  if IsAdminInstallMode then Args := Args + ' -TsfGeneration ' + LingxiTsfGeneration;
  if LingxiInstallMode = limUpgradeTsf then Args := Args + ' -ExistingTsf';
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
#ifdef LingxiWithTsf
  if IsAdminInstallMode and not LingxiLockMaintenance() then
  begin
    Result := 'Lingxi keyboard maintenance is in progress. Please retry Setup.';
    Exit;
  end;
#endif
  Result := LingxiClassifyInstall(LingxiInstallMode);
  if Result <> '' then Exit;
#ifdef LingxiWithTsf
  Result := LingxiPrepareTsf();
  if Result <> '' then Exit;
#endif
  if LingxiFreshInstall() then Exit;
  ExtractTemporaryFile('lingxi-upgrade-files.ps1');
  ExtractTemporaryFile('lingxi-install-manifest.json');
#ifdef LingxiWithTsf
  if IsAdminInstallMode then ExtractTemporaryFile('windows-tsf-delete.ps1');
  if IsAdminInstallMode then ExtractTemporaryFile('windows-tsf-retirement.ps1');
#endif
  case LingxiRunUpgradePhase('begin') of
    0: LingxiUpgradeActive := True;
    30: Result := 'A Lingxi file that Setup must replace is in use. Exit the Lingxi desktop app or close the application holding the file shown in the Setup log, then retry.';
    31: Result := LingxiRecoveryMessage();
  else
    Result := 'Setup could not prepare a safe upgrade. No installed files were changed. See the setup log.';
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  CommitResult: Integer;
begin
  if CurStep <> ssPostInstall then Exit;
  try
    if LingxiUpgradeActive and (LingxiRunUpgradePhase('verify') <> 0) then
      RaiseException('Lingxi was not completely updated. Setup will try to restore the previous installation.');
#ifdef LingxiWithTsf
    if IsAdminInstallMode then
    begin
      LingxiRecordTsfGeneration();
      if LingxiInstallMode = limUpgradeTsf then
      begin
        if LingxiRunUpgradePhase('activate-tsf') <> 0 then
          RaiseException('Could not switch the Lingxi keyboard to the new DLL.');
      end
      else LingxiInstallTsf();
    end;
#endif
    if LingxiUpgradeActive then
    begin
      try
        CommitResult := LingxiRunUpgradePhase('commit');
      except
        Log(GetExceptionMessage);
        CommitResult := 32;
      end;
#ifdef LingxiWithTsf
      if (CommitResult <> 0) and (CommitResult <> 33) and IsAdminInstallMode and (LingxiInstallMode = limUpgradeDesktop) then
      begin
        { Directory.Move is the commit point. An inaccessible directory does not prove a commit. }
        if LingxiGetFileAttributes(LingxiUpgradeRoot + '.lingxi-upgrade-recovery') = -1 then
        begin
          if DLLGetLastError <> 2 then
          begin
            LingxiTsfRollbackIncomplete := True;
            RaiseException(LingxiRecoveryMessage());
          end;
          LingxiUpgradeActive := False;
          Log('Lingxi upgrade committed before the helper failed. Keeping the new keyboard and files.');
          SuppressibleMsgBox('Lingxi was updated, but Setup could not confirm final cleanup. See the Setup log.', mbInformation, MB_OK, IDOK);
          Exit;
        end;
        LingxiRollbackTsf(True, True);
        if not LingxiTsfRollbackIncomplete then
          RaiseException('Lingxi could not finish the update. Setup will try to restore the previous installation.');
      end;
#endif
      if (CommitResult <> 0) and (CommitResult <> 33) then RaiseException(LingxiRecoveryMessage());
      LingxiUpgradeActive := False;
      if CommitResult = 33 then
        SuppressibleMsgBox('Lingxi was updated, but Setup could not arrange automatic cleanup. The old DLL was retained. See the Setup log.', mbInformation, MB_OK, IDOK);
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
