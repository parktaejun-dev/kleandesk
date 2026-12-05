(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.buildKleanDeskQuery = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  function escapeMText(value) {
    return String(value).replace(/"/g, '""');
  }

  function buildKleanDeskQuery(folderPath, largeMB, oldYears) {
    var path = escapeMText(String(folderPath).trim());
    var large = Number(largeMB) > 0 ? Number(largeMB) : 100;
    var years = Number(oldYears) > 0 ? Number(oldYears) : 2;

    return 'let\n' +
'    FolderPath = "' + path + '",\n' +
'    LargeMB = ' + large + ',\n' +
'    OldYears = ' + years + ',\n' +
'    Source = Folder.Files(FolderPath),\n' +
'    Removed = Table.RemoveColumns(Source,{"Content","Attributes","Date accessed","Date created"}),\n' +
'    AddedMB = Table.AddColumn(Removed, "SizeMB", each Number.Round([Size] / 1024 / 1024, 2), type number),\n' +
'    AddedReasons = Table.AddColumn(AddedMB, "Reasons", each\n' +
'        Text.Combine(List.RemoveNulls({\n' +
'            if (try [Size] otherwise 0) = 0 then "빈 파일" else null,\n' +
'            if (try [Size] otherwise 0) >= LargeMB * 1024 * 1024 then "대용량" else null,\n' +
'            if (try DateTime.Date([Date modified]) < Date.AddYears(DateTime.Date(DateTime.LocalNow()), -OldYears) otherwise false) then "오래됨" else null,\n' +
'            if Text.Contains([Name], "(1") or Text.Contains([Name], "복사본") or Text.Contains([Name], "_최종") or Text.Contains([Name], "_final", Comparer.OrdinalIgnoreCase) then "이름중복·버전" else null\n' +
'        }), ", "), type text),\n' +
'    AddedPriority = Table.AddColumn(AddedReasons, "Priority", each\n' +
'        if [Reasons] = "" then 9\n' +
'        else if Text.Contains([Reasons], "빈 파일") then 1\n' +
'        else if Text.Contains([Reasons], "이름중복") then 2\n' +
'        else if Text.Contains([Reasons], "오래됨") then 3\n' +
'        else 4, Int64.Type),\n' +
'    Sorted = Table.Sort(AddedPriority,{{"Priority", Order.Ascending},{"Size", Order.Descending}}),\n' +
'    Selected = Table.SelectColumns(Sorted,{"Name","Extension","SizeMB","Date modified","Folder Path","Reasons"}),\n' +
'    Renamed = Table.RenameColumns(Selected,{{"Name","파일명"},{"Extension","확장자"},{"SizeMB","크기(MB)"},{"Date modified","수정일"},{"Folder Path","폴더 경로"},{"Reasons","정리 후보"}})\n' +
'in\n' +
'    Renamed';
  }

  return buildKleanDeskQuery;
});
