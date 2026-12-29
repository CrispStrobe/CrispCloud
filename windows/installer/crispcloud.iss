#ifndef BundleDir
  #error BundleDir is required
#endif
#ifndef AppVersion
  #error AppVersion is required
#endif
#ifndef OutputDirPath
  #error OutputDirPath is required
#endif
#ifndef OutputName
  #error OutputName is required
#endif

[Setup]
AppId={{361FA60A-41A1-469B-B52B-B97FD90990BC}
AppName=CrispCloud
AppVersion={#AppVersion}
AppPublisher=CrispStrobe
AppPublisherURL=https://github.com/CrispStrobe/CrispCloud
DefaultDirName={localappdata}\Programs\CrispCloud
DefaultGroupName=CrispCloud
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDirPath}
OutputBaseFilename={#OutputName}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\crisp_cloud.exe
VersionInfoVersion={#AppVersion}
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\CrispCloud"; Filename: "{app}\crisp_cloud.exe"; WorkingDir: "{app}"

[Run]
Filename: "{app}\crisp_cloud.exe"; Description: "Launch CrispCloud"; Flags: nowait postinstall skipifsilent runasoriginaluser
