type
  TLingxiInstallMode = (limFresh, limUpgradeDesktop, limUpgradeTsf);

var
  LingxiInstallMode: TLingxiInstallMode;

function LingxiClassifyInstall(var Mode: TLingxiInstallMode): String;
var
  Args, Scope: String;
  ExitCode: Integer;
begin
  Result := 'Setup could not verify ownership of the existing Lingxi installation. No files were changed.';
  ExtractTemporaryFile('lingxi-install-state.ps1');
  if IsAdminInstallMode then Scope := 'machine' else Scope := 'user';
  Args := '-NoProfile -NonInteractive -File ' + AddQuotes(ExpandConstant('{tmp}\lingxi-install-state.ps1')) +
    ' -Scope ' + Scope + ' -InstallRoot ' + AddQuotes(WizardDirValue) +
    ' -AppId "{#LingxiAppId}" -Clsid {#LingxiClsidId} -Profile {#LingxiProfileId}';
#ifdef LingxiWithTsf
  Args := Args + ' -WithTsf';
#endif
  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), Args, '', SW_HIDE,
    ewWaitUntilTerminated, ExitCode) then Exit;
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

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := LingxiClassifyInstall(LingxiInstallMode);
  if Result <> '' then Exit;
#ifdef LingxiWithTsf
  Result := LingxiPrepareTsf();
  if Result <> '' then Exit;
#endif
  if LingxiInstallMode <> limFresh then
    Result := 'This package does not yet support safe replacement of the existing installation.';
end;

#ifdef LingxiWithTsf
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and IsAdminInstallMode and (LingxiInstallMode <> limUpgradeTsf) then
    LingxiInstallTsf();
end;
#endif
