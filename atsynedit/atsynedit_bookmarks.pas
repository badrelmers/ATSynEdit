{
Copyright (C) Alexey Torgashin, uvviewsoft.com
License: MPL 2.0 or LGPL
}
unit ATSynEdit_Bookmarks;

{$mode objfpc}{$H+}
{$ModeSwitch advancedrecords}
{$ScopedEnums on}

interface

uses
  Classes, SysUtils,
  ATStringProc,
  ATSynEdit_Globals,
  ATSynEdit_FGL;

type
  TATBookmarkAutoDelete = (
    DontDelete,
    Delete,
    ByOption
    );

type
  { TATBookmarkData }

  TATBookmarkData = packed record
    Tag: integer;
    LineNum: integer;
    Kind: word;
    AutoDelete: TATBookmarkAutoDelete;
    ShowInBookmarkList: boolean;
    Hint: PChar;
  end;

  { TATBookmarkItem }

  PATBookmarkItem = ^TATBookmarkItem;
  TATBookmarkItem = record
    Data: TATBookmarkData;
    class operator =(const a, b: TATBookmarkItem): boolean;
    constructor Assign(const AData: TATBookmarkData);
  end;

  { TATBookmarkItems }

  TATBookmarkItems = class(specialize TFPGList<TATBookmarkItem>)
  protected
    procedure Deref(Item: Pointer); override;
  public
    function ItemPtr(AIndex: integer): PATBookmarkItem;
  end;

type
  { TATBookmarks }

  TATBookmarks = class
  private
    FList: TATBookmarkItems;
    FModified: boolean;
    function GetItemPtr(N: integer): PATBookmarkItem;
  public
    constructor Create; virtual;
    destructor Destroy; override;
    procedure Clear;
    procedure Delete(N: integer);
    procedure DeleteForLine(ALine: integer);
    function DeleteByTag(ATag: integer): boolean;
    function Count: integer;
    function IsIndexValid(N: integer): boolean;
    property ItemPtr[N: integer]: PATBookmarkItem read GetItemPtr; default;
    procedure Add(const AData: TATBookmarkData; AToggle: boolean=false);
    procedure Append(const AData: TATBookmarkData);
    function Find(ALineNum: integer): integer;
    function FindNearest(ALineNum: integer; out AExactMatch: boolean): integer;
    function FindHintForLine(ALineNum: integer): string;
    procedure DeleteDups;
    //2026.12 (CudaText #6740): sort the list by LineNum (needed after
    //UpdateLineMap/Moved, which can break the sorted order)
    procedure SortByLineNum;
    //2026.12 (CudaText #6740): move items to new line indexes given by
    //AMap[old index] (permutation made by sort/reverse/shuffle commands);
 //items on lines not covered by the map are clamped into the map's range
    procedure UpdateLineMap(const AMap: TATIntArray);
    procedure Update(AChange: TATLineChangeKind; ALine, AItemCount, ALineCount: integer);
    property Modified: boolean read FModified write FModified;
  end;

implementation

uses
  Math;

{ TATBookmarkItems }

procedure TATBookmarkItems.Deref(Item: Pointer);
begin
  with PATBookmarkItem(Item)^ do
    if Data.Hint<>nil then
    begin
      StrDispose(Data.Hint);
      Data.Hint:= nil;
    end;
end;

function TATBookmarkItems.ItemPtr(AIndex: integer): PATBookmarkItem;
begin
  Result:= PATBookmarkItem(InternalGet(AIndex));
end;

{ TATBookmarkItem }

class operator TATBookmarkItem.=(const a, b: TATBookmarkItem): boolean;
begin
  Result:= false;
end;

constructor TATBookmarkItem.Assign(const AData: TATBookmarkData);
begin
  Data.Tag:= AData.Tag;
  Data.LineNum:= AData.LineNum;
  Data.Kind:= AData.Kind;
  Data.AutoDelete:= AData.AutoDelete;
  Data.ShowInBookmarkList:= AData.ShowInBookmarkList;
  if Data.Hint<>nil then
    StrDispose(Data.Hint);
  if AData.Hint<>nil then
    Data.Hint:= StrNew(AData.Hint)
  else
    Data.Hint:= nil;
end;

{ TATBookmarks }

function TATBookmarks.GetItemPtr(N: integer): PATBookmarkItem;
begin
  Result:= FList.ItemPtr(N);
end;

constructor TATBookmarks.Create;
begin
  inherited;
  FList:= TATBookmarkItems.Create;
end;

destructor TATBookmarks.Destroy;
begin
  Clear;
  FreeAndNil(FList);
  inherited;
end;

procedure TATBookmarks.Clear;
begin
  FList.Clear;
end;

procedure TATBookmarks.Delete(N: integer); inline;
begin
  FList.Delete(N);
end;

procedure TATBookmarks.DeleteForLine(ALine: integer); inline;
var
  N: integer;
begin
  N:= Find(ALine);
  if N>=0 then
    Delete(N);
end;

function TATBookmarks.DeleteByTag(ATag: integer): boolean;
var
  i, j: integer;
begin
  Result:= false;
  i:= FList.Count;
  repeat
    Dec(i);
    if i<0 then Break;
    if FList[i].Data.Tag=ATag then
    begin
      Result:= true;
      j:= i;
      while (j>0) and (FList[j-1].Data.Tag=ATag) do
        Dec(j);
      FList.DeleteRange(j, i);
      i:= j;
    end;
  until false;
end;

function TATBookmarks.Count: integer; inline;
begin
  Result:= FList.Count;
end;

function TATBookmarks.IsIndexValid(N: integer): boolean; inline;
begin
  Result:= (N>=0) and (N<FList.Count);
end;

procedure TATBookmarks.Append(const AData: TATBookmarkData);
{
Action doesn't do these:
- Search for already existing bookmark for the same line index
- Sorting of internal bookmarks list
- Firing of event about bookmarks change
- Rapainting of editor
}
var
  Item: TATBookmarkItem;
begin
  Item:= Default(TATBookmarkItem);
  Item.Assign(AData);
  FList.Add(Item);

  Modified:= true;
end;

procedure TATBookmarks.Add(const AData: TATBookmarkData; AToggle: boolean=false);
var
  Item: TATBookmarkItem;
  N: integer;
  bExact: boolean;
begin
  N:= FindNearest(AData.LineNum, bExact);
  if N<0 then
  begin
    //not found bookmark for bigger line: append
    Item:= Default(TATBookmarkItem);
    Item.Assign(AData);
    FList.Add(Item);
  end
  else
  begin
    if bExact then
    begin
      //bookmark exists
      if AToggle then
        FList.Delete(N)
      else
      begin
        Item:= Default(TATBookmarkItem);
        Item.Assign(AData);
        ItemPtr[N]^.Assign(AData);
      end;
    end
    else
    begin
      //found bookmark for bigger line: insert before it
      Item:= Default(TATBookmarkItem);
      Item.Assign(AData);
      FList.Insert(N, Item);
    end;
  end;

  Modified:= true;
end;

procedure TATBookmarks.DeleteDups;
var
  Item1, Item2: PATBookmarkItem;
  i: integer;
begin
  for i:= Count-1 downto 1 do
  begin
    Item1:= GetItemPtr(i);
    Item2:= GetItemPtr(i-1);
    if Item1^.Data.LineNum=Item2^.Data.LineNum then
      Delete(i);
  end;
end;

function _CompareBookmarkItems(const Item1, Item2: TATBookmarkItem): integer;
begin
  Result:= Item1.Data.LineNum-Item2.Data.LineNum;
end;

procedure TATBookmarks.SortByLineNum;
begin
  if Count>1 then
    FList.Sort(@_CompareBookmarkItems);
end;

procedure TATBookmarks.UpdateLineMap(const AMap: TATIntArray);
//see comment in declaration
var
  Item: PATBookmarkItem;
  i, N: integer;
begin
  if Length(AMap)=0 then exit;
  for i:= 0 to Count-1 do
  begin
    Item:= FList.ItemPtr(i);
    N:= Item^.Data.LineNum;
    if (N>=0) and (N<Length(AMap)) then
      N:= AMap[N]
    else
    if N>High(AMap) then
      N:= High(AMap)
    else
      N:= 0;
    Item^.Data.LineNum:= N;
  end;
  SortByLineNum;
  FModified:= true;
end;

function TATBookmarks.Find(ALineNum: integer): integer;
var
  a, b, m, dif: integer;
begin
  Result:= -1;
  a:= 0;
  b:= Count-1;

  repeat
    if a>b then exit;
    m:= (a+b+1) div 2;

    dif:= FList.ItemPtr(m)^.Data.LineNum-ALineNum;
    if dif=0 then
      exit(m);
    if dif>0 then
      b:= m-1
    else
      a:= m+1;
  until false;
end;

function TATBookmarks.FindNearest(ALineNum: integer; out AExactMatch: boolean): integer;
var
  a, b, m, dif: integer;
begin
  Result:= -1;
  AExactMatch:= false;

  a:= 0;
  b:= Count-1;

  repeat
    if a>b then
    begin
      while IsIndexValid(a-1) and (FList.ItemPtr(a-1)^.Data.LineNum>=ALineNum) do
        Dec(a);
      if IsIndexValid(a) then
        Result:= a;
      exit;
    end;

    m:= (a+b+1) div 2;

    dif:= FList.ItemPtr(m)^.Data.LineNum-ALineNum;
    if dif=0 then
    begin
      AExactMatch:= true;
      exit(m);
    end;
    if dif>0 then
      b:= m-1
    else
      a:= m+1;
  until false;
end;

function TATBookmarks.FindHintForLine(ALineNum: integer): string;
var
  N: integer;
begin
  Result:= '';
  N:= Find(ALineNum);
  if N>=0 then
    Result:= GetItemPtr(N)^.Data.Hint;
end;


procedure TATBookmarks.Update(AChange: TATLineChangeKind;
  ALine, AItemCount, ALineCount: integer);
var
  Item: PATBookmarkItem;
  NNewCount, NewLine, i: integer;
  fAutoDel: TATBookmarkAutoDelete;
begin
  case AChange of
    TATLineChangeKind.Edited:
      begin
      end;

    TATLineChangeKind.Added:
      begin
        for i:= 0 to Count-1 do
        begin
          Item:= FList.ItemPtr(i);
          if Item^.Data.LineNum>=ALine then
          begin
            Item^.Data.LineNum+= AItemCount;
            FModified:= true;
          end;
        end;
      end;

    TATLineChangeKind.DeletedAll:
      begin
        if Count>0 then
        begin
          Clear;
          FModified:= true;
        end;
      end;

    TATLineChangeKind.Loaded:
      begin
        //2026.12 (CudaText #6740): loading replaced the document:
        //clamp the bookmarks into it (old line indexes may point past
        //the new end), then drop duplicates on one line
        if ALineCount>0 then
        begin
          for i:= 0 to Count-1 do
          begin
            Item:= FList.ItemPtr(i);
            if Item^.Data.LineNum>=ALineCount then
            begin
              Item^.Data.LineNum:= ALineCount-1;
              FModified:= true;
            end;
          end;
          DeleteDups;
        end;
      end;

    TATLineChangeKind.Moved:
      begin
        //line moved from ALine to AItemCount (CudaText #6740):
        //bookmark follows its line, like other line-anchored items
        if ALine<>AItemCount then
        begin
          for i:= 0 to Count-1 do
          begin
            Item:= FList.ItemPtr(i);
            Item^.Data.LineNum:= MapLineIndexOnMove(Item^.Data.LineNum, ALine, AItemCount);
          end;
          SortByLineNum;
          FModified:= true;
        end;
      end;

    TATLineChangeKind.Deleted:
      begin
        for i:= 0 to AItemCount-1 do
        begin
          NewLine:= Find(ALine+i);

          if (NewLine>=0) then
          begin
            fAutoDel:= FList.ItemPtr(NewLine)^.Data.AutoDelete;
            if (fAutoDel=TATBookmarkAutoDelete.Delete) or ((fAutoDel=TATBookmarkAutoDelete.ByOption) and ATEditorOptions.BookmarksAutoDelete) then
            begin
              Delete(NewLine);
              FModified:= true;
              NewLine:= -1;
            end;
          end;
        end;

        //line count after the deletion; ALineCount is the old count, because
        //Deleted events are fired before the physical deletion (CudaText #6740)
        NNewCount:= ALineCount-AItemCount;

        for i:= Count-1 downto 0 do
        begin
          Item:= FList.ItemPtr(i);

          if Item^.Data.LineNum>=ALine then
          begin
            //2026.12 (CudaText #6740): all bookmarks at/after the deleted
            //block are moved up; result is clamped to the new last line,
            //this fixes out-of-bounds bookmarks when the deletion reaches
            //the end of document (the old "keep it on the last line" special
            //case is covered by the LineNum>=ALine condition too).
            //When the deletion removes the entire document, the bookmark's
            //line is gone: remove the bookmark (a fake line will be re-added
            //by the caller, the bookmark must not jump onto it)
            if NNewCount<=0 then
            begin
              Delete(i);
              Continue;
            end;
            NewLine:= Max(Item^.Data.LineNum-AItemCount, ALine);
            if NewLine>=NNewCount then
              NewLine:= NNewCount-1;
            if NewLine<0 then
              NewLine:= 0;
            Item^.Data.LineNum:= NewLine;
            FModified:= true;
          end;
        end;

        //dups may appear, if many bookmarks were in 1 block
        DeleteDups;
      end;
  end;
end;


end.
