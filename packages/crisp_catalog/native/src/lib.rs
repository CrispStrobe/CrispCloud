//! Native metadata-only catalogue backend. No credentials or file contents.
//! CAF interchange reuses the explicitly MIT-licensed CrispSorter crate slice.
use crispcat_format::{
    caf,
    index::{FileEntry, FileIndex},
};
use rusqlite::{Connection, OpenFlags, params, params_from_iter, types::Value as SqlValue};
use serde_json::{Value, json};
use std::{
    ffi::{CStr, CString, c_char},
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};
type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
const MAX_BYTES: u64 = 9_007_199_254_740_991;
const VERSION: i64 = 2;
const FILE_NAME_SQL: &str = "substr(path, CASE WHEN parent='' THEN 1 ELSE length(parent)+2 END)";
mod jobs;
fn text<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| format!("Missing {key}").into())
}
fn number(v: &Value, key: &str, default: u64) -> Result<u64> {
    match v.get(key) {
        None => Ok(default),
        Some(x) => x.as_u64().ok_or_else(|| format!("Invalid {key}").into()),
    }
}
fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}
fn utf8(path: &Path) -> Result<&str> {
    path.to_str()
        .ok_or_else(|| "Non-UTF-8 pathname cannot be represented in this catalogue".into())
}
fn relative(path: &Path) -> Result<String> {
    let mut parts = Vec::new();
    for part in path.components() {
        match part {
            std::path::Component::Normal(x) => parts.push(x.to_str().ok_or("Non-UTF-8 pathname")?),
            std::path::Component::CurDir => (),
            _ => return Err("Expected a relative path without '..'".into()),
        }
    }
    Ok(parts.join("/"))
}
fn parent(path: &str) -> &str {
    path.rsplit_once('/').map(|x| x.0).unwrap_or("")
}
fn add_issue(db: &Connection, path: &str, code: &str, detail: &str) -> Result<()> {
    db.execute("UPDATE meta SET issues=issues+1 WHERE id=1", [])?;
    let n: i64 = db.query_row("SELECT issues FROM meta WHERE id=1", [], |r| r.get(0))?;
    if n <= 256 {
        db.execute(
            "INSERT INTO issues VALUES (?1,?2,?3)",
            params![path, code, detail],
        )?;
    }
    db.execute("UPDATE entries SET complete=0 WHERE path=?1", [path])?;
    Ok(())
}
fn create(db: &Connection, root: &str, origin: &str) -> Result<()> {
    db.execute_batch("CREATE TABLE meta(id INTEGER PRIMARY KEY CHECK(id=1), version INTEGER NOT NULL, root TEXT NOT NULL,
        created INTEGER NOT NULL, origin TEXT NOT NULL, issues INTEGER NOT NULL DEFAULT 0,
        skipped_links INTEGER NOT NULL DEFAULT 0, skipped_special INTEGER NOT NULL DEFAULT 0,
        visited INTEGER NOT NULL DEFAULT 0, excluded_catalogue INTEGER NOT NULL DEFAULT 0, complete INTEGER NOT NULL DEFAULT 1, header TEXT, catalogue_id TEXT NOT NULL DEFAULT (lower(hex(randomblob(16)))), independent_paths INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE entries(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, parent TEXT, kind INTEGER NOT NULL, depth INTEGER NOT NULL,
        bytes INTEGER NOT NULL DEFAULT 0, files INTEGER NOT NULL DEFAULT 0, dirs INTEGER NOT NULL DEFAULT 0,
        complete INTEGER NOT NULL DEFAULT 1, mtime INTEGER);
      CREATE TABLE issues(path TEXT, code TEXT, detail TEXT);")?;
    db.execute(
        "INSERT INTO meta(id,version,root,created,origin) VALUES(1,?1,?2,?3,?4)",
        params![VERSION, root, now(), origin],
    )?;
    db.execute(
        "INSERT INTO entries(path,parent,kind,depth) VALUES('',NULL,1,0)",
        [],
    )?;
    Ok(())
}
fn aggregate(db: &Connection, request: &Value) -> Result<()> {
    // Depth-ordered updates touch each edge once. Do not build the whole tree
    // in the Dart heap or run one subtree query per directory.
    let mut stmt = db.prepare("SELECT path,parent FROM entries ORDER BY depth DESC")?;
    let mut read_entry =
        db.prepare("SELECT bytes,files,dirs,complete,kind FROM entries WHERE path=?1")?;
    let mut add_to_parent = db.prepare(
        "UPDATE entries SET bytes=bytes+?1,files=files+?2,dirs=dirs+?3,
         complete=complete AND ?4 WHERE path=?5 AND bytes<=?6",
    )?;
    let mut rows = stmt.query([])?;
    let mut processed = 0u64;
    while let Some(row) = rows.next()? {
        if processed.is_multiple_of(256) {
            jobs::check(request)?;
            jobs::update(request, json!({"phase":"aggregating","entries":processed}));
        }
        processed += 1;
        let path: String = row.get(0)?;
        if path.is_empty() {
            continue;
        }
        // Values may have changed as deeper descendants were aggregated.
        let (bytes, files, dirs, complete, kind): (i64, i64, i64, bool, i64) = read_entry
            .query_row([&path], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
            })?;
        let par: String = row.get(1)?;
        let applied = add_to_parent.execute(params![
            bytes,
            files,
            dirs + i64::from(kind == 1),
            complete,
            par,
            MAX_BYTES as i64 - bytes
        ])?;
        if applied != 1 {
            db.query_row("SELECT bytes FROM entries WHERE path=?1", [&par], |row| {
                row.get::<_, i64>(0)
            })?;
            return Err(
                "Catalogue exceeds the exact byte-reporting range; previous catalogue preserved"
                    .into(),
            );
        }
    }
    db.execute_batch("CREATE INDEX by_parent ON entries(parent,bytes DESC,path);
      CREATE INDEX largest_files ON entries(kind,bytes DESC,path); CREATE INDEX depth_rank ON entries(depth,bytes DESC,path);
      UPDATE meta SET complete=(issues=0 AND (SELECT complete FROM entries WHERE path='')) WHERE id=1;")?;
    Ok(())
}
fn open(path: &str) -> Result<Connection> {
    let db = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    db.pragma_update(None, "query_only", true)?;
    db.execute_batch("BEGIN")?;
    let version: i64 = db.query_row("SELECT version FROM meta WHERE id=1", [], |r| r.get(0))?;
    if version != 1 && version != VERSION {
        return Err("Unsupported catalogue version".into());
    }
    Ok(db)
}
fn info(db: &Connection) -> Result<Value> {
    let mut value=db.query_row("SELECT m.root,m.created,m.origin,m.complete,m.issues,m.skipped_links,m.skipped_special,m.visited,e.bytes,e.files,e.dirs,m.excluded_catalogue
      FROM meta m JOIN entries e ON e.path='' WHERE m.id=1", [], |r| Ok(json!({
        "root":r.get::<_,String>(0)?,"indexedAtUnix":r.get::<_,i64>(1)?,"origin":r.get::<_,String>(2)?,
        "complete":r.get::<_,bool>(3)?,"issueCount":r.get::<_,i64>(4)?,"linksSkipped":r.get::<_,i64>(5)?,
        "specialEntriesSkipped":r.get::<_,i64>(6)?,"entriesVisited":r.get::<_,i64>(7)?,
        "bytes":r.get::<_,i64>(8)?,"files":r.get::<_,i64>(9)?,"directories":r.get::<_,i64>(10)?,
        "measurement":"logical_file_bytes","historical":true,"schemaVersion":VERSION,"catalogueFilesSkipped":r.get::<_,i64>(11)?
    })))?;
    let version: i64 = db.query_row("SELECT version FROM meta WHERE id=1", [], |r| r.get(0))?;
    let id: String = if version >= 2 {
        db.query_row("SELECT catalogue_id FROM meta WHERE id=1", [], |r| r.get(0))?
    } else {
        let path = Path::new(db.path().ok_or("Missing catalogue path")?);
        let stat = std::fs::metadata(path)?;
        format!(
            "legacy-{}-{}-{:?}-{}",
            value["indexedAtUnix"],
            stat.len(),
            stat.modified()?,
            value["bytes"]
        )
    };
    value["catalogueId"] = json!(id);
    value["schemaVersion"] = json!(version);
    let header: Option<String> =
        db.query_row("SELECT header FROM meta WHERE id=1", [], |r| r.get(0))?;
    value["sourceCapturedAtUnix"] = header
        .and_then(|s| serde_json::from_str::<Value>(&s).ok())
        .map(|v| v["date"].clone())
        .unwrap_or(Value::Null);
    let has_independent_paths: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM pragma_table_info('meta') WHERE name='independent_paths')",
        [], |row| row.get(0),
    )?;
    let independent_paths = has_independent_paths && db.query_row(
        "SELECT independent_paths FROM meta WHERE id=1", [], |row| row.get::<_, bool>(0),
    )?;
    value["incrementalRefresh"] = json!(independent_paths &&
        value["origin"] == "native_scan" && value["complete"] == true &&
        value["linksSkipped"] == 0 && value["specialEntriesSkipped"] == 0 &&
        value["catalogueFilesSkipped"] == 0);
    Ok(value)
}
fn staging(
    destination: &Path,
    replace: bool,
    request: &Value,
    build: impl FnOnce(&mut Connection) -> Result<()>,
) -> Result<Value> {
    publish_staged(destination, replace, request, |db| {
        db.execute_batch("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; BEGIN IMMEDIATE")?;
        build(db)?;
        aggregate(db, request)?;
        if request["indexFilenames"] == true {
            build_filename_index(db, request)?;
        }
        db.execute_batch("COMMIT; PRAGMA optimize;")?;
        Ok(())
    })
}

fn build_filename_index(db: &Connection, request: &Value) -> Result<()> {
    jobs::check(request)?;
    jobs::update(request, json!({"phase":"indexing_names"}));
    db.execute_batch(&format!(
        "CREATE VIRTUAL TABLE filename_search USING fts5(name,content='',tokenize='trigram');
         INSERT INTO filename_search(rowid,name) SELECT rowid,{FILE_NAME_SQL} FROM entries WHERE kind=0;"
    ))?;
    Ok(())
}

fn publish_staged(
    destination: &Path,
    replace: bool,
    request: &Value,
    build: impl FnOnce(&mut Connection) -> Result<()>,
) -> Result<Value> {
    if destination.exists() && !replace {
        return Err("Output exists; use --replace to publish a new catalogue".into());
    }
    let dir = destination
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let temp = tempfile::Builder::new()
        .prefix(".crisp-catalog-")
        .tempfile_in(dir)?;
    let mut db = Connection::open(temp.path())?;
    install_interrupt(&db, request)?;
    verify_output_receipt(destination, request)?;
    build(&mut db)?;
    let result = info(&db)?;
    db.close().map_err(|(_, e)| e)?;
    temp.as_file().sync_all()?;
    jobs::check(request)?;
    jobs::update(request, json!({"phase":"publishing"}));
    verify_output_receipt(destination, request)?;
    if replace {
        temp.persist(destination).map_err(|e| e.error)?;
    } else {
        temp.persist_noclobber(destination).map_err(|e| e.error)?;
    }
    Ok(result)
}
fn scan(v: &Value) -> Result<Value> {
    let root = Path::new(text(v, "path")?).canonicalize()?;
    if !root.is_dir() {
        return Err("Choose a directory to index".into());
    }
    if let Some(expected) = v["expectedRoot"].as_str() {
        if utf8(&root)? != expected {
            return Err(
                "Choose the original root folder; create a new catalogue for a different source"
                    .into(),
            );
        }
    }
    let destination = Path::new(text(v, "output")?);
    let absolute_output = destination
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."))
        .canonicalize()?
        .join(destination.file_name().ok_or("Missing output name")?);
    let cap = number(v, "maxEntries", 0)?;
    let depth_cap = number(v, "maxDepth", 0)?;
    staging(destination, v["replace"] == true, v, |db| {
        create(db, utf8(&root)?, "native_scan")?;
        // SQLite's filename can use a different Windows path prefix from jwalk.
        // Normalize it before matching the staging file and journal siblings.
        let staging_path =
            PathBuf::from(db.path().ok_or("Missing staging database path")?).canonicalize()?;
        let mut excluded =
            std::collections::HashSet::from([absolute_output.clone(), staging_path.clone()]);
        for base in [&absolute_output, &staging_path] {
            for suffix in ["-journal", "-wal", "-shm"] {
                let mut path = base.as_os_str().to_os_string();
                path.push(suffix);
                excluded.insert(PathBuf::from(path));
            }
        }
        let (visited, hard_links) = scan_entries(db, v, &root, &root, &excluded, cap, depth_cap)?;
        db.execute(
            "UPDATE meta SET visited=?1,independent_paths=?2",
            params![visited as i64, cfg!(unix) && !hard_links],
        )?;
        let issues: i64 = db.query_row("SELECT issues FROM meta WHERE id=1", [], |r| r.get(0))?;
        if issues > 0 && destination.exists() && v["allowPartial"] != true {
            return Err("Incomplete refresh would replace an existing catalogue. Previous catalogue preserved; use --allow-partial only after reviewing the scan limits/access failures".into());
        }
        Ok(())
    })
}
fn scan_entries(
    db: &Connection,
    v: &Value,
    root: &Path,
    start: &Path,
    excluded: &std::collections::HashSet<PathBuf>,
    cap: u64,
    depth_cap: u64,
) -> Result<(u64, bool)> {
    let (mut visited, mut files, mut directories) = (0u64, 0u64, 0u64);
    let mut hard_links = false;
    let depth_offset = start.strip_prefix(root)?.components().count();
    let mut walker = jwalk::WalkDir::new(start)
        .skip_hidden(false)
        .follow_links(false)
        .parallelism(if start == root {
            jwalk::Parallelism::RayonNewPool(4)
        } else {
            jwalk::Parallelism::Serial
        });
    if depth_cap > 0 {
        walker = walker.max_depth(depth_cap as usize);
    }
    let mut bytes = 0u64;
    let mut insert = db.prepare("INSERT INTO entries(path,parent,kind,depth,bytes,files,mtime) VALUES(?1,?2,?3,?4,?5,?6,?7)")?;
    for result in walker {
        jobs::check(v)?;
        if visited.is_multiple_of(256) {
            jobs::update(
                v,
                json!({"phase":"scanning","entries":visited,"files":files,"directories":directories,"bytes":bytes}),
            );
        }
        if cap > 0 && visited >= cap {
            add_issue(db, "", "entry_limit", "Explicit entry budget reached")?;
            break;
        }
        visited += 1;
        let mut entry = match result {
            Ok(e) => e,
            Err(e) => {
                add_issue(db, "", "traversal", &e.to_string())?;
                continue;
            }
        };
        if start == root && entry.depth() == 0 {
            if let Some(e) = entry.read_children_error.take() {
                add_issue(db, "", "unreadable_directory", &e.to_string())?;
            }
            continue;
        }
        let path = entry.path();
        if excluded.contains(&path) {
            db.execute(
                "UPDATE meta SET excluded_catalogue=excluded_catalogue+1",
                [],
            )?;
            continue;
        }
        let rel = match path.strip_prefix(root).ok().and_then(|p| relative(p).ok()) {
            Some(x) => x,
            None => {
                add_issue(
                    db,
                    "",
                    "unrepresentable_path",
                    "A pathname cannot be represented as UTF-8",
                )?;
                continue;
            }
        };
        let par = parent(&rel);
        if entry.file_type().is_symlink() {
            db.execute("UPDATE meta SET skipped_links=skipped_links+1", [])?;
            continue;
        }
        if !entry.file_type().is_dir() && !entry.file_type().is_file() {
            db.execute("UPDATE meta SET skipped_special=skipped_special+1", [])?;
            continue;
        }
        let metadata = match std::fs::symlink_metadata(&path) {
            Ok(x)
                if (x.is_dir() && entry.file_type().is_dir())
                    || (x.is_file() && entry.file_type().is_file()) =>
            {
                x
            }
            Ok(_) => {
                add_issue(
                    db,
                    par,
                    "changed_type",
                    "Entry changed type during scanning",
                )?;
                continue;
            }
            Err(e) => {
                add_issue(db, par, "unreadable_metadata", &e.to_string())?;
                continue;
            }
        };
        let is_dir = metadata.is_dir();
        if is_dir {
            directories += 1;
        } else {
            hard_links |= shares_inode(&metadata);
            files += 1;
            bytes = bytes.saturating_add(metadata.len());
        }
        if metadata.len() > MAX_BYTES && !is_dir {
            return Err("File exceeds exact byte-reporting bound".into());
        }
        let depth = (depth_offset + entry.depth()) as i64;
        insert.execute(params![
            rel,
            par,
            i64::from(is_dir),
            depth,
            if is_dir { 0 } else { metadata.len() as i64 },
            i64::from(!is_dir),
            modified_seconds(&metadata)
        ])?;
        if let Some(e) = entry.read_children_error.take() {
            add_issue(db, &rel, "unreadable_directory", &e.to_string())?;
        }
        if is_dir && depth_cap > 0 && entry.depth() as u64 >= depth_cap {
            add_issue(db, &rel, "depth_limit", "Explicit depth budget reached")?;
        }
    }
    Ok((visited, hard_links))
}

#[cfg(unix)]
fn shares_inode(metadata: &std::fs::Metadata) -> bool {
    use std::os::unix::fs::MetadataExt;
    metadata.nlink() > 1
}

#[cfg(not(unix))]
fn shares_inode(_: &std::fs::Metadata) -> bool {
    false
}

fn modified_seconds(metadata: &std::fs::Metadata) -> Option<i64> {
    i64::try_from(
        metadata
            .modified()
            .ok()?
            .duration_since(UNIX_EPOCH)
            .ok()?
            .as_secs(),
    )
    .ok()
}

fn contains_path(ancestor: &str, path: &str) -> bool {
    ancestor == path
        || path
            .strip_prefix(ancestor)
            .is_some_and(|suffix| suffix.starts_with('/'))
}

fn changed_paths(request: &Value) -> Result<Vec<&str>> {
    let raw = request["changedPaths"]
        .as_array()
        .ok_or("Missing catalogue changes")?;
    if raw.is_empty() || raw.len() > 32 {
        return Err("A delta refresh requires one to 32 affected paths".into());
    }
    let mut paths = Vec::new();
    for path in raw {
        let path = path.as_str().ok_or("Invalid affected path")?;
        if path.contains(['\\', '\0', ':'])
            || path.split('/').any(|part| matches!(part, "" | "." | ".."))
        {
            return Err("Invalid relative catalogue change path".into());
        }
        paths.push(path);
    }
    paths.sort_unstable_by_key(|path| path.len());
    let mut roots: Vec<&str> = Vec::new();
    for path in paths {
        if !roots.iter().any(|ancestor| contains_path(ancestor, path)) {
            roots.push(path);
        }
    }
    Ok(roots)
}

/// A disappeared final component represents a deletion. A vanished or linked
/// ancestor means the change batch cannot prove its scope.
fn changed_path_metadata(root: &Path, relative: &str) -> Result<Option<std::fs::Metadata>> {
    let mut path = root.to_path_buf();
    let mut parts = relative.split('/').peekable();
    while let Some(part) = parts.next() {
        path.push(part);
        let last = parts.peek().is_none();
        match std::fs::symlink_metadata(&path) {
            Ok(metadata) if last => return Ok(Some(metadata)),
            Ok(metadata) if metadata.is_dir() => {}
            Err(error) if last && error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error.into()),
            Ok(_) => {
                return Err("An affected path now has a linked or non-directory ancestor".into())
            }
        }
    }
    Err("Empty catalogue change path".into())
}

fn refresh_changes(request: &Value) -> Result<Value> {
    let changes = changed_paths(request)?;
    let root = Path::new(text(request, "path")?).canonicalize()?;
    let output = Path::new(text(request, "output")?);
    let expected_root = text(request, "expectedRoot")?;
    text(request, "expectedCatalogueId")?;
    if !root.is_dir()
        || utf8(&root)? != expected_root
        || !std::fs::symlink_metadata(output)?.is_file()
        || output.canonicalize()?.starts_with(&root)
    {
        return Err("Choose the indexed root and keep the catalogue outside that folder".into());
    }
    let previous = open(utf8(output)?)?;
    verify_receipt(request, &previous)?;
    let baseline = info(&previous)?;
    if baseline["root"] != expected_root || baseline["incrementalRefresh"] != true {
        return Err("This catalogue requires a full folder refresh".into());
    }
    publish_staged(output, true, request, move |db| {
        backup_catalogue(&previous, db, request)?;
        db.execute_batch("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; BEGIN IMMEDIATE")?;
        let mut visited = baseline["entriesVisited"]
            .as_u64()
            .ok_or("Missing catalogue scan count")?;
        let indexed = has_filename_index(db)?;
        let mut remove = db.prepare(&format!("DELETE FROM entries WHERE {SUBTREE_SQL}"))?;
        let mut clear_names = indexed
            .then(|| {
                db.prepare(&format!(
                    "INSERT INTO filename_search(filename_search,rowid,name)
             SELECT 'delete',rowid,{FILE_NAME_SQL} FROM entries WHERE kind=0 AND {SUBTREE_SQL}"
                ))
            })
            .transpose()?;
        let mut add_names = indexed
            .then(|| {
                db.prepare(&format!(
                    "INSERT INTO filename_search(rowid,name)
             SELECT rowid,{FILE_NAME_SQL} FROM entries WHERE kind=0 AND {SUBTREE_SQL}"
                ))
            })
            .transpose()?;
        let mut directories = db.prepare(&format!(
            "SELECT path FROM entries WHERE kind=1 AND {SUBTREE_SQL} ORDER BY depth DESC"
        ))?;
        let mut update_totals = db.prepare(
            "UPDATE entries AS directory SET (bytes,files,dirs,complete) = (
                SELECT coalesce(sum(bytes),0),coalesce(sum(files),0),
                       coalesce(sum(dirs+(kind=1)),0),coalesce(min(complete),1)
                FROM entries AS child WHERE child.parent=directory.path
             ) WHERE path=?1 AND kind=1 RETURNING bytes",
        )?;
        let mut parents = std::collections::BTreeSet::new();
        let mut ancestors = std::collections::BTreeSet::new();
        for change in changes {
            jobs::check(request)?;
            // '/' immediately precedes '0' in SQLite's binary collation.
            let start = format!("{change}/");
            let end = format!("{change}0");
            if let Some(clear) = &mut clear_names {
                clear.execute(params![change, start, end])?;
            }
            visited = visited
                .checked_sub(remove.execute(params![change, start, end])? as u64)
                .ok_or("Catalogue scan count disagrees with its entries")?;
            visited += rescan_changed_path(db, request, &root, change)?;
            if let Some(add) = &mut add_names {
                add.execute(params![change, start, end])?;
            }
            let mut rows = directories.query(params![change, start, end])?;
            while let Some(row) = rows.next()? {
                jobs::check(request)?;
                recompute_directory(&mut update_totals, row.get_ref(0)?.as_str()?)?;
            }
            let parent_path = parent(change);
            if !parent_path.is_empty() {
                parents.insert(parent_path);
            }
            let mut ancestor = parent_path;
            loop {
                ancestors.insert(ancestor);
                if ancestor.is_empty() {
                    break;
                }
                ancestor = parent(ancestor);
            }
        }
        let mut ancestors: Vec<_> = ancestors.into_iter().collect();
        ancestors.sort_unstable_by_key(|path| std::cmp::Reverse(path.len()));
        for path in ancestors {
            recompute_directory(&mut update_totals, path)?;
        }
        for parent in parents {
            let metadata = changed_path_metadata(&root, parent)?
                .filter(std::fs::Metadata::is_dir)
                .ok_or("An affected parent is missing or became a link")?;
            db.execute(
                "UPDATE entries SET mtime=?1 WHERE path=?2",
                params![modified_seconds(&metadata), parent],
            )?;
        }
        let issues: i64 =
            db.query_row("SELECT issues FROM meta WHERE id=1", [], |row| row.get(0))?;
        if issues != 0 {
            return Err(
                "An affected path could not be scanned; previous catalogue preserved".into(),
            );
        }
        db.execute(
            "UPDATE meta SET visited=?1,created=?2,catalogue_id=lower(hex(randomblob(16)))",
            params![visited as i64, now()],
        )?;
        if !indexed && request["indexFilenames"] == true {
            build_filename_index(db, request)?;
        }
        db.execute_batch("COMMIT")?;
        Ok(())
    })
}

const SUBTREE_SQL: &str = "(path=?1 OR (path>=?2 AND path<?3))";

fn recompute_directory(update: &mut rusqlite::Statement<'_>, path: &str) -> Result<()> {
    let bytes: i64 = update.query_row([path], |row| row.get(0))?;
    if bytes > MAX_BYTES as i64 {
        return Err(
            "Catalogue exceeds the exact byte-reporting range; previous catalogue preserved".into(),
        );
    }
    Ok(())
}

fn rescan_changed_path(db: &Connection, request: &Value, root: &Path, change: &str) -> Result<u64> {
    let Some(metadata) = changed_path_metadata(root, change)? else {
        return Ok(0);
    };
    if metadata.file_type().is_symlink() || (!metadata.is_file() && !metadata.is_dir()) {
        db.execute(
            "UPDATE meta SET skipped_links=skipped_links+?1,skipped_special=skipped_special+?2",
            params![
                metadata.file_type().is_symlink(),
                !metadata.file_type().is_symlink()
            ],
        )?;
        return Ok(1);
    }
    let start = root.join(change);
    if start.canonicalize()? != start {
        return Err("An affected path became a link".into());
    }
    let (visited, hard_links) = scan_entries(db, request, root, &start, &Default::default(), 0, 0)?;
    if hard_links {
        return Err("An affected file has hard links; refresh the whole folder".into());
    }
    Ok(visited)
}

fn has_filename_index(db: &Connection) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='filename_search' AND type='table')",
        [],
        |row| row.get(0),
    )?)
}
fn import_caf(v: &Value) -> Result<Value> {
    let path = Path::new(text(v, "path")?);
    let output = Path::new(text(v, "output")?);
    if output.exists() && output.canonicalize()? == path.canonicalize()? {
        return Err("CAF input and catalogue output must differ".into());
    }
    jobs::update(v, json!({"phase":"reading_caf"}));
    let idx = caf::read_file_cancellable(path, &|| jobs::cancelled(v))?;
    let root = idx.root_path.to_string_lossy().replace('\\', "/");
    staging(
        Path::new(text(v, "output")?),
        v["replace"] == true,
        v,
        |db| {
            create(db, &idx.root_path.to_string_lossy(), "caf_import")?;
            db.execute(
                "UPDATE meta SET header=?1",
                [serde_json::to_string(&idx.header)?],
            )?;
            let mut dirs = std::collections::HashSet::from([String::new()]);
            for (directory, mtime) in &idx.directories {
                jobs::check(v)?;
                let full = directory.to_string_lossy().replace('\\', "/");
                let prefix = format!("{}/", root.trim_end_matches('/'));
                let rel = if root.is_empty() {
                    full.as_str()
                } else {
                    full.strip_prefix(&prefix)
                        .ok_or("CAF directory outside root")?
                };
                let rel = relative(Path::new(rel))?;
                dirs.insert(rel.clone());
                db.execute(
                    "INSERT INTO entries(path,parent,kind,depth,mtime) VALUES(?1,?2,1,?3,?4)",
                    params![rel, parent(&rel), rel.split('/').count() as i64, *mtime],
                )?;
            }
            let unknown: std::collections::HashSet<_> = idx.unknown_size_paths.iter().collect();
            for (position, entry) in idx.all_files.iter().enumerate() {
                if position % 256 == 0 {
                    jobs::check(v)?;
                    jobs::update(
                        v,
                        json!({"phase":"importing","entries":position,"total":idx.all_files.len()}),
                    );
                }
                let full = entry.path.to_string_lossy().replace('\\', "/");
                let prefix = format!("{}/", root.trim_end_matches('/'));
                let rel = if root.is_empty() {
                    full.as_str()
                } else {
                    full.strip_prefix(&prefix)
                        .ok_or("CAF file is outside its root")?
                };
                let rel = relative(Path::new(rel))?;
                let parts: Vec<_> = rel.split('/').collect();
                for depth in 1..parts.len() {
                    let dir = parts[..depth].join("/");
                    if dirs.insert(dir.clone()) {
                        db.execute(
                            "INSERT INTO entries(path,parent,kind,depth) VALUES(?1,?2,1,?3)",
                            params![dir, parent(&dir), depth as i64],
                        )?;
                    }
                }
                if entry.size > MAX_BYTES {
                    return Err("CAF file exceeds exact byte-reporting bound".into());
                }
                db.execute("INSERT INTO entries(path,parent,kind,depth,bytes,files,mtime) VALUES(?1,?2,0,?3,?4,1,?5)",params![rel,parent(&rel),parts.len() as i64,if unknown.contains(&entry.path){0}else{entry.size as i64},entry.mtime])?;
            }
            for path in &idx.unknown_size_paths {
                let full = path.to_string_lossy().replace('\\', "/");
                let prefix = format!("{}/", root.trim_end_matches('/'));
                let rel = full.strip_prefix(&prefix).unwrap_or(&full);
                add_issue(db,rel,"legacy_unknown_size","Legacy CAF zero-size record does not establish exact size; excluded from known byte totals")?;
            }
            // CAF cannot establish source coverage or preserve our error history.
            add_issue(db,"","caf_coverage_unknown","CAF import is historical; source coverage, skipped links and scan errors are not encoded. Legacy v1-v6 zero-size file values are reported as unknown, not invented bytes.")?;
            db.execute("UPDATE meta SET visited=(SELECT count(*) FROM entries)", [])?;
            Ok(())
        },
    )
}
fn query(v: &Value) -> Result<Value> {
    let db = open(text(v, "index")?)?;
    verify_receipt(v, &db)?;
    install_interrupt(&db, v)?;
    let sub = relative(Path::new(v["path"].as_str().unwrap_or("")))?;
    let top = number(v, "top", 20)?;
    let offset = number(v, "offset", 0)?;
    if offset > i64::MAX as u64 {
        return Err("Offset exceeds the query range".into());
    }
    let order = match v["order"].as_str().unwrap_or("size") {
        "size" => "bytes DESC,path",
        "name" => "kind DESC,path COLLATE NOCASE,path",
        "date" => "mtime DESC,path",
        _ => return Err("Unknown catalogue sort order".into()),
    };
    if !(1..=10000).contains(&top) {
        return Err("top must be 1..10000".into());
    }
    let mut report = info(&db)?;
    let root = report["root"].as_str().unwrap().to_owned();
    let display = |rel: &str| {
        if rel.is_empty() {
            root.clone()
        } else {
            let windows = if report["origin"] == "caf_import" {
                root.contains('\\') || root.as_bytes().get(1) == Some(&b':')
            } else {
                cfg!(windows)
            };
            let separator = if windows { "\\" } else { "/" };
            format!(
                "{}{}{}",
                root.trim_end_matches(['/', '\\']),
                separator,
                if windows {
                    rel.replace('/', "\\")
                } else {
                    rel.to_owned()
                }
            )
        }
    };
    let node=db.query_row("SELECT bytes,files,dirs,complete,depth,kind FROM entries WHERE path=?1",[&sub],|r|Ok(json!({
        "path":display(&sub),"bytes":r.get::<_,i64>(0)?,"files":r.get::<_,i64>(1)?,"directories":r.get::<_,i64>(2)?,
        "complete":r.get::<_,bool>(3)?,"depth":r.get::<_,i64>(4)?,"type":if r.get::<_,i64>(5)?==1{"directory"}else{"file"}
    })))?;
    let files = v["filesOnly"] == true;
    let dirs = v["directoriesOnly"] == true;
    if files && dirs {
        return Err("Choose files or directories".into());
    }
    let recursive = v["recursive"] == true || files;
    let prefix = if sub.is_empty() {
        String::new()
    } else {
        format!("{sub}/")
    };
    let upper = format!("{prefix}\u{10ffff}");
    let search = v["search"].as_str().unwrap_or("");
    let mut conditions = vec!["path<>?1", "path>=?2", "path<?3"];
    if !recursive {
        conditions.push("parent=?1");
    }
    if files {
        conditions.push("kind=0");
    }
    if dirs {
        conditions.push("kind=1");
    }
    let name_only = v["nameOnly"] == true;
    let search_field = if name_only { FILE_NAME_SQL } else { "path" };
    let search_condition = format!("(?4='' OR instr(lower({search_field}),lower(?4))>0)");
    conditions.push(&search_condition);
    let minimum = number(v, "minBytes", 0)?;
    let maximum = number(v, "maxBytes", MAX_BYTES)?;
    if minimum > maximum || maximum > MAX_BYTES {
        return Err("Invalid size filter".into());
    }
    let extension = v["extension"].as_str().unwrap_or("");
    if extension.contains(['/', '\\']) {
        return Err("Invalid extension filter".into());
    }
    let after = number(v, "modifiedAfter", 0)?;
    let before = number(v, "modifiedBefore", i64::MAX as u64)?;
    if after > before || before > i64::MAX as u64 {
        return Err("Invalid date filter".into());
    }
    conditions.extend([
        "bytes>=?5 AND bytes<=?6",
        "(?7='' OR (kind=0 AND lower(substr(path,-length(?7)))=lower(?7)))",
        "(?8=0 OR mtime>=?8) AND (?9=9223372036854775807 OR mtime<=?9)",
    ]);
    let exact = relative(Path::new(v["exactPath"].as_str().unwrap_or("")))?;
    conditions.push("(?10='' OR path=?10)");
    let mut bindings: Vec<SqlValue> = vec![
        sub.into(),
        prefix.into(),
        upper.into(),
        search.to_owned().into(),
        (minimum as i64).into(),
        (maximum as i64).into(),
        extension.to_owned().into(),
        (after as i64).into(),
        (before as i64).into(),
        exact.into(),
    ];
    // Keep literal matching semantics. Trigrams reduce the candidate set for
    // ordinary filename queries, while old catalogues and other terms use the scan.
    if name_only && files && (3..=128).contains(&search.len())
        && search.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"-_. ".contains(&byte))
        && has_filename_index(&db)?
    {
        conditions.push("rowid IN (SELECT rowid FROM filename_search WHERE filename_search MATCH ?11)");
        bindings.push(format!("\"{search}\"").into());
    }
    let predicate = conditions.join(" AND ");
    let total: Option<i64> = if v["countMatches"] == true {
        Some(db.query_row(
            &format!("SELECT count(*) FROM entries WHERE {predicate}"),
            params_from_iter(&bindings),
            |r| r.get(0),
        )?)
    } else {
        None
    };
    jobs::check(v)?;
    let sql = format!(
        "SELECT path,kind,bytes,files,dirs,complete,mtime FROM entries WHERE {predicate} ORDER BY {order} LIMIT ? OFFSET ?"
    );
    bindings.extend([
        SqlValue::Integer(top as i64),
        SqlValue::Integer(offset as i64),
    ]);
    let mut stmt = db.prepare(&sql)?;
    let rows=stmt.query_map(params_from_iter(&bindings),|r|{
      let path:String=r.get(0)?;
      Ok(json!({"path":display(&path),"relativePath":path,"type":if r.get::<_,i64>(1)?==1{"directory"}else{"file"},
        "bytes":r.get::<_,i64>(2)?,"files":r.get::<_,i64>(3)?,"directories":r.get::<_,i64>(4)?,"complete":r.get::<_,bool>(5)?,"mtimeUnix":r.get::<_,Option<i64>>(6)?}))
    })?.collect::<std::result::Result<Vec<_>,_>>()?;
    let mut issues = db.prepare("SELECT path,code,detail FROM issues")?;
    let issues=issues.query_map([],|r|Ok(json!({"path":r.get::<_,String>(0)?,"code":r.get::<_,String>(1)?,"detail":r.get::<_,String>(2)?})))?.collect::<std::result::Result<Vec<_>,_>>()?;
    report["catalogueTotals"] = json!({"bytes":report["bytes"],"files":report["files"],"directories":report["directories"]});
    for key in ["bytes", "files", "directories"] {
        report[key] = node[key].clone();
    }
    report["root"] = node;
    report["totalMatches"] = json!(total);
    report["offset"] = json!(offset);
    report["hasMore"] = json!(
        total
            .map(|n| (offset + rows.len() as u64) < n as u64)
            .unwrap_or(rows.len() as u64 == top)
    );
    report["entries"] = json!(rows);
    report["issues"] = json!(issues);
    Ok(report)
}
fn export_caf(v: &Value) -> Result<Value> {
    let db = open(text(v, "index")?)?;
    verify_receipt(v, &db)?;
    let report = info(&db)?;
    let allow_loss = v["allowLossy"] == true;
    if !allow_loss && report["complete"] != true {
        return Err("CAF cannot retain completeness diagnostics; review --allow-lossy to export only observed files".into());
    }
    let unknown: i64 = db.query_row(
        "SELECT count(*) FROM issues WHERE code='legacy_unknown_size'",
        [],
        |r| r.get(0),
    )?;
    if unknown > 0 {
        return Err("Cannot export CAF entries with unknown sizes; retain the native catalogue or rescan the original source".into());
    }
    let output = Path::new(text(v, "output")?);
    let input = Path::new(text(v, "index")?).canonicalize()?;
    if output.exists() && output.canonicalize()? == input {
        return Err("CAF output must differ from catalogue database".into());
    }
    if output.exists() && v["replace"] != true {
        return Err("Output exists; use --replace".into());
    }
    let root = report["root"].as_str().unwrap();
    let mut idx = FileIndex::new(PathBuf::from(root), root.contains('\\'));
    let header: Option<String> =
        db.query_row("SELECT header FROM meta WHERE id=1", [], |r| r.get(0))?;
    if let Some(header) = header {
        idx.header = serde_json::from_str(&header)?;
    }
    let mut directories =
        db.prepare("SELECT path,mtime FROM entries WHERE kind=1 AND path<>'' ORDER BY path")?;
    let mut directory_rows = directories.query([])?;
    while let Some(row) = directory_rows.next()? {
        jobs::check(v)?;
        let path: String = row.get(0)?;
        let mtime: Option<i64> = row.get(1)?;
        let time = mtime
            .and_then(|x| u32::try_from(x).ok())
            .ok_or("CAF directory timestamp is unknown or outside its representable range")?;
        idx.directories.push((Path::new(root).join(path), time));
    }
    let mut stmt = db.prepare("SELECT path,bytes,mtime FROM entries WHERE kind=0 ORDER BY path")?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        jobs::check(v)?;
        if idx.all_files.len().is_multiple_of(256) {
            jobs::update(
                v,
                json!({"phase":"exporting","entries":idx.all_files.len()}),
            );
        }
        let path: String = row.get(0)?;
        let mtime: Option<i64> = row.get(2)?;
        let time = mtime
            .and_then(|x| u32::try_from(x).ok())
            .ok_or("CAF requires representable unsigned 32-bit timestamps; output unchanged")?;
        // No duplicate-finder buckets are needed for an export.
        idx.all_files.push(FileEntry::new(
            Path::new(root).join(path),
            u64::try_from(row.get::<_, i64>(1)?)?,
            time,
        ));
    }
    // The newer CrispSorter codec permits a UTF-8 extension. Classic Cathy
    // and the reviewed Python Catfish reader interpret Latin-1 only, so do
    // not silently emit that extension from our compatibility export.
    for value in std::iter::once(root)
        .chain([
            idx.header.label.as_str(),
            idx.header.alias.as_str(),
            idx.header.comment.as_str(),
        ])
        .chain(idx.all_files.iter().map(|e| e.path.to_str().unwrap_or("")))
        .chain(idx.directories.iter().map(|e| e.0.to_str().unwrap_or("")))
    {
        if value.chars().any(|c| c as u32 > 255) {
            return Err("Classic CAF requires Latin-1 names; use the Unicode-native .crispindex catalogue instead".into());
        }
    }
    let temp = tempfile::Builder::new().prefix(".crisp-caf-").tempfile_in(
        output
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new(".")),
    )?;
    let captured = if report["origin"] == "caf_import" {
        report["sourceCapturedAtUnix"].as_u64().unwrap_or(0)
    } else {
        report["indexedAtUnix"]
            .as_u64()
            .ok_or("Missing source capture date")?
    };
    caf::write_file_cancellable(temp.path(), &idx, u32::try_from(captured)?, &|| {
        jobs::cancelled(v)
    })?;
    jobs::check(v)?;
    if v["replace"] == true {
        temp.persist(output).map_err(|e| e.error)?;
    } else {
        temp.persist_noclobber(output).map_err(|e| e.error)?;
    }
    Ok(
        json!({"output":text(v,"output")?,"version":8,"files":idx.len(),"lossy":report["complete"]!=true,"sourceCapturedAtUnix":captured,"exportedAtUnix":now(),
      "limitations":["Latin-1 names only","No completeness diagnostics","Second-resolution unsigned 32-bit timestamps"]}),
    )
}
fn install_interrupt(db: &Connection, v: &Value) -> Result<()> {
    let request = v.clone();
    db.progress_handler(10000, Some(move || jobs::cancelled(&request)))?;
    Ok(())
}
fn verify_output_receipt(path: &Path, v: &Value) -> Result<()> {
    if v["expectedCatalogueId"].is_string() {
        verify_receipt(v, &open(utf8(path)?)?)?;
    }
    Ok(())
}
fn backup_catalogue(source: &Connection, target: &mut Connection, request: &Value) -> Result<()> {
    let backup = rusqlite::backup::Backup::new(source, target)?;
    loop {
        jobs::check(request)?;
        match backup.step(256)? {
            rusqlite::backup::StepResult::Done => return Ok(()),
            rusqlite::backup::StepResult::More => (),
            _ => return Err("Catalogue is busy; try again when its writer finishes".into()),
        }
        jobs::update(
            request,
            json!({"phase":"copying","remaining":backup.progress().remaining}),
        );
    }
}
fn copy_catalogue(v: &Value) -> Result<Value> {
    let source = open(text(v, "index")?)?;
    install_interrupt(&source, v)?;
    verify_receipt(v, &source)?;
    let output = Path::new(text(v, "output")?);
    if output.exists() {
        if output.canonicalize()? == Path::new(text(v, "index")?).canonicalize()? {
            return Err("Choose a separate catalogue copy".into());
        }
        if v["replace"] != true {
            return Err("Output exists".into());
        }
    }
    let temp = tempfile::Builder::new()
        .prefix(".crisp-catalog-copy-")
        .tempfile_in(
            output
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .unwrap_or(Path::new(".")),
        )?;
    let mut target = Connection::open(temp.path())?;
    backup_catalogue(&source, &mut target, v)?;
    target.close().map_err(|(_, e)| e)?;
    temp.as_file().sync_all()?;
    jobs::check(v)?;
    if v["replace"] == true {
        temp.persist(output).map_err(|e| e.error)?;
    } else {
        temp.persist_noclobber(output).map_err(|e| e.error)?;
    }
    Ok(json!({"output":text(v,"output")?,"catalogueId":info(&source)?["catalogueId"]}))
}
fn validate_catalogue(v: &Value) -> Result<Value> {
    let db = open(text(v, "index")?)?;
    install_interrupt(&db, v)?;
    verify_receipt(v, &db)?;
    jobs::update(v, json!({"phase":"validating"}));
    let check: String = db.query_row("PRAGMA quick_check", [], |r| r.get(0))?;
    if check != "ok" {
        return Err(format!("Catalogue integrity check failed: {check}").into());
    }
    info(&db)
}
fn verify_receipt(v: &Value, db: &Connection) -> Result<()> {
    if let Some(expected) = v["expectedCatalogueId"].as_str() {
        if info(db)?["catalogueId"] != expected {
            return Err(
                "Catalogue changed since it was opened; reopen it before continuing".into(),
            );
        }
    }
    Ok(())
}
pub fn execute(v: &Value) -> Result<Value> {
    let op = text(v, "op")?;
    if op == "cancel" {
        return jobs::cancel(v);
    }
    if op == "status" {
        return jobs::status(v);
    }
    if op == "forget_job" {
        jobs::finish(v);
        return Ok(json!({"forgotten":true}));
    }
    jobs::begin(v)?;
    let result = (|| {
        jobs::check(v)?;
        match op {
            "scan" => scan(v),
            "refresh_changes" => refresh_changes(v),
            "import" => import_caf(v),
            "query" => query(v),
            "info" => info(&open(text(v, "index")?)?),
            "export" => export_caf(v),
            "copy" => copy_catalogue(v),
            "validate" => validate_catalogue(v),
            _ => Err("Unknown catalogue operation".into()),
        }
    })();
    let result = if result.is_err() && jobs::cancelled(v) {
        Err(std::io::Error::new(
            std::io::ErrorKind::Interrupted,
            "Catalogue operation stopped; previous output preserved",
        )
        .into())
    } else {
        result
    };
    jobs::finish(v);
    result
}
/// C API owns the returned string until `crisp_catalog_free`. Requests are
/// bounded JSON; metadata rows stay in SQLite/Rust instead of crossing FFI.
///
/// # Safety
/// `request` must be null or point to a readable NUL-terminated byte string
/// that remains valid and unmodified for the entire call. Free the returned
/// allocation exactly once with `crisp_catalog_free`.
#[no_mangle]
pub unsafe extern "C" fn crisp_catalog_call(request: *const c_char) -> *mut c_char {
    let response = std::panic::catch_unwind(|| {
        if request.is_null() {
            return json!({"error":"Null request"});
        }
        let bytes = CStr::from_ptr(request).to_bytes();
        if bytes.len() > 1024 * 1024 {
            return json!({"error":"Request exceeds 1 MiB"});
        }
        match serde_json::from_slice::<Value>(bytes)
            .map_err(|e| e.into())
            .and_then(|v| execute(&v))
        {
            Ok(value) => json!({"result":value}),
            Err(e) => {
                let cancelled=e.downcast_ref::<std::io::Error>().is_some_and(|e|e.kind()==std::io::ErrorKind::Interrupted)
                    || e.downcast_ref::<caf::CafError>().is_some_and(|e| matches!(e,caf::CafError::Io(e) if e.kind()==std::io::ErrorKind::Interrupted));
                json!({"error":e.to_string(),"code":if cancelled {"cancelled"}else{"catalogue_failed"}})
            },
        }
    })
    .unwrap_or_else(|_| json!({"error":"Native catalogue operation failed"}));
    CString::new(response.to_string()).unwrap().into_raw()
}
/// Releases a response allocated by `crisp_catalog_call`.
///
/// # Safety
/// `value` must be null or a still-owned pointer returned by `crisp_catalog_call`.
/// It must not have been freed already, and no thread may access it during or
/// after this call.
#[no_mangle]
pub unsafe extern "C" fn crisp_catalog_free(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn scan_fixture() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("source");
        std::fs::create_dir_all(root.join("folder/empty")).unwrap();
        std::fs::write(root.join("a"), [0; 20]).unwrap();
        std::fs::write(root.join("folder/big"), [0; 50]).unwrap();
        let output = temp.path().join("volume.crispindex");
        (temp, root, output)
    }

    #[cfg(unix)]
    #[test]
    fn refresh_changes_updates_subtrees_totals_and_filename_index() {
        let (_temp, root, output) = scan_fixture();
        std::fs::write(root.join("untouched.txt"), [0; 3]).unwrap();
        std::fs::write(root.join("obsolete.txt"), [0; 5]).unwrap();
        let baseline = execute(&json!({"op":"scan","path":root,"output":output,"indexFilenames":true})).unwrap();
        std::fs::write(root.join("untouched.txt"), [0; 99]).unwrap();
        std::fs::write(root.join("a"), [1; 30]).unwrap();
        std::fs::remove_file(root.join("obsolete.txt")).unwrap();
        std::fs::rename(root.join("folder"), root.join("renamed")).unwrap();
        std::fs::write(root.join("renamed/report.pdf"), [1; 9]).unwrap();
        let request = json!({
            "op":"refresh_changes", "path":root, "output":output,
            "expectedRoot":baseline["root"], "expectedCatalogueId":baseline["catalogueId"],
            "changedPaths":["renamed/report.pdf", "a", "folder", "renamed", "obsolete.txt"],
            "indexFilenames":true,
        });
        let result = execute(&request).unwrap();
        assert_eq!(result["bytes"], 92);
        assert_eq!(result["files"], 4);
        assert_eq!(result["directories"], 2);
        assert_ne!(result["catalogueId"], baseline["catalogueId"]);
        let found = execute(&json!({
            "op":"query", "index":output, "nameOnly":true,
            "filesOnly":true, "search":"report", "countMatches":true,
        })).unwrap();
        assert_eq!(found["totalMatches"], 1);
        assert_eq!(found["entries"][0]["relativePath"], "renamed/report.pdf");
        let removed = execute(&json!({
            "op":"query", "index":output, "nameOnly":true,
            "filesOnly":true, "search":"obsolete", "countMatches":true,
        })).unwrap();
        assert_eq!(removed["totalMatches"], 0);
        assert!(execute(&request).is_err());

        let mut next = request;
        next["expectedCatalogueId"] = result["catalogueId"].clone();
        next["changedPaths"] = json!(["../outside"]);
        assert!(execute(&next).is_err());
        assert_eq!(execute(&json!({"op":"info", "index":output})).unwrap()["catalogueId"], result["catalogueId"]);
    }

    #[cfg(unix)]
    #[test]
    fn delta_refresh_refuses_linked_ancestors_and_preserves_receipt() {
        let (temp, root, output) = scan_fixture();
        let baseline = execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        let outside = temp.path().join("outside");
        std::fs::rename(root.join("folder"), &outside).unwrap();
        std::os::unix::fs::symlink(&outside, root.join("folder")).unwrap();
        assert!(execute(&json!({
            "op":"refresh_changes", "path":root, "output":output,
            "expectedRoot":baseline["root"], "expectedCatalogueId":baseline["catalogueId"],
            "changedPaths":["folder/big"],
        })).is_err());
        assert_eq!(execute(&json!({"op":"info", "index":output})).unwrap()["catalogueId"], baseline["catalogueId"]);
    }

    #[cfg(unix)]
    #[test]
    fn hard_links_require_full_catalogue_reconciliation() {
        let (_temp, root, output) = scan_fixture();
        let baseline = execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        assert_eq!(baseline["incrementalRefresh"], true);
        std::fs::hard_link(root.join("a"), root.join("alias")).unwrap();
        assert!(execute(&json!({
            "op":"refresh_changes", "path":root, "output":output,
            "expectedRoot":baseline["root"], "expectedCatalogueId":baseline["catalogueId"],
            "changedPaths":["alias"],
        })).is_err());
        assert_eq!(execute(&json!({"op":"info", "index":output})).unwrap()["catalogueId"], baseline["catalogueId"]);
        let full = execute(&json!({"op":"scan","path":root,"output":output,"replace":true})).unwrap();
        assert_eq!(full["incrementalRefresh"], false);
    }
    #[test]
    fn scan_aggregates_and_offline_queries() {
        let (_temp, root, output) = scan_fixture();
        let result = execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        assert_eq!(result["bytes"], 70);
        assert_eq!(result["files"], 2);
        assert_eq!(result["directories"], 2);
        assert_eq!(result["complete"], true);
        std::fs::remove_dir_all(&root).unwrap();
        let query = execute(&json!({"op":"query","index":output})).unwrap();
        assert_eq!(query["entries"][0]["bytes"], 50);
        assert_eq!(query["entries"][0]["type"], "directory");
        let files =
            execute(&json!({"op":"query","index":output,"filesOnly":true,"top":1})).unwrap();
        assert_eq!(files["entries"][0]["relativePath"], "folder/big");
        let sub = execute(&json!({"op":"query","index":output,"path":"folder"})).unwrap();
        assert_eq!(sub["root"]["bytes"], 50);
        assert_eq!(sub["entries"].as_array().unwrap().len(), 2);
    }
    #[test]
    fn filename_search_ignores_matching_parent_paths() {
        let (_temp, root, output) = scan_fixture();
        execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        let files = execute(
            &json!({"op":"query","index":output,"filesOnly":true,"search":"folder","nameOnly":true,"countMatches":true}),
        ).unwrap();
        assert_eq!(files["totalMatches"], 0);
        assert_eq!(files["entries"], json!([]));
        let hits = execute(
            &json!({"op":"query","index":output,"filesOnly":true,"search":"BIG","nameOnly":true,"countMatches":true}),
        ).unwrap();
        assert_eq!(hits["totalMatches"], 1);
        assert_eq!(hits["entries"][0]["relativePath"], "folder/big");
        let root_file = execute(
            &json!({"op":"query","index":output,"filesOnly":true,"search":"A","nameOnly":true}),
        )
        .unwrap();
        assert_eq!(root_file["entries"][0]["relativePath"], "a");
    }
    #[test]
    fn indexed_and_linear_filename_search_agree() {
        let (_temp, root, output) = scan_fixture();
        let output_without_index = output.with_extension("linear.crispindex");
        std::fs::write(root.join("folder/mixed-case-report.txt"), []).unwrap();
        std::fs::write(root.join("folder/mixed-cases.txt"), []).unwrap();
        std::fs::write(root.join("mixed-cases.txt"), []).unwrap();
        execute(&json!({"op":"scan","path":root,"output":output,"indexFilenames":true})).unwrap();
        execute(&json!({"op":"scan","path":root,"output":output_without_index})).unwrap();
        // VACUUM is allowed to change implicit rowids. The generated index
        // identifies entries by their explicit, stable INTEGER PRIMARY KEY.
        Connection::open(&output)
            .unwrap()
            .execute_batch("VACUUM")
            .unwrap();
        for term in ["MIXED-CASE", "big", "a", "missing", "%", "folder"] {
            let request = |index: &Path| {
                execute(&json!({
                    "op":"query","index":index,"filesOnly":true,"search":term,
                    "nameOnly":true,"countMatches":true,"order":"name","top":1
                }))
                .unwrap()
            };
            let indexed = request(&output);
            let linear = request(&output_without_index);
            for key in ["entries", "totalMatches", "hasMore"] {
                assert_eq!(indexed[key], linear[key], "search {term:?}: {key}");
            }
        }
    }
    #[test]
    fn partial_limits_and_existing_publication_are_explicit() {
        let (_temp, root, output) = scan_fixture();
        let first =
            execute(&json!({"op":"scan","path":root,"output":output,"maxEntries":1})).unwrap();
        assert_eq!(first["complete"], false);
        let previous = std::fs::read(&output).unwrap();
        assert!(execute(&json!({"op":"scan","path":root,"output":output})).is_err());
        assert!(execute(
            &json!({"op":"scan","path":root.join("missing"),"output":output,"replace":true})
        )
        .is_err());
        assert_eq!(std::fs::read(&output).unwrap(), previous);
        assert_eq!(
            execute(&json!({"op":"scan","path":root,"output":output,"replace":true})).unwrap()
                ["complete"],
            true
        );
    }
    #[test]
    fn caf_round_trip_preserves_empty_directories_and_warns_about_coverage() {
        let (temp, root, output) = scan_fixture();
        execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        let caf = temp.path().join("volume.caf");
        let exported =
            execute(&json!({"op":"export","index":output,"output":caf,"allowLossy":true})).unwrap();
        assert_eq!(exported["files"], 2);
        assert_eq!(exported["lossy"], false);
        let imported = temp.path().join("imported.crispindex");
        let imported = execute(&json!({"op":"import","path":caf,"output":imported})).unwrap();
        assert_eq!(imported["bytes"], 70);
        assert_eq!(imported["complete"], false);
        assert_eq!(imported["directories"], 2);
    }
    #[test]
    fn unicode_is_preserved_natively_and_caf_failure_preserves_output() {
        let (temp, root, output) = scan_fixture();
        std::fs::write(root.join("漢字.txt"), [0; 4]).unwrap();
        execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        let caf = temp.path().join("volume.caf");
        std::fs::write(&caf, b"previous").unwrap();
        let error = execute(
            &json!({"op":"export","index":output,"output":caf,"replace":true,"allowLossy":true}),
        )
        .unwrap_err();
        assert!(error.to_string().contains("Latin-1"));
        assert_eq!(std::fs::read(&caf).unwrap(), b"previous");
        let query = execute(&json!({"op":"query","index":output,"search":"漢字","recursive":true}))
            .unwrap();
        assert_eq!(query["entries"].as_array().unwrap().len(), 1);
    }
    #[test]
    fn malformed_import_does_not_replace_a_saved_index() {
        let (temp, root, output) = scan_fixture();
        execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        let old = std::fs::read(&output).unwrap();
        let caf = temp.path().join("bad.caf");
        std::fs::write(&caf, b"bad caf").unwrap();
        assert!(
            execute(&json!({"op":"import","path":caf,"output":output,"replace":true})).is_err()
        );
        assert_eq!(std::fs::read(&output).unwrap(), old);
        assert!(execute(&json!({"op":"query","index":output,"path":"../outside"})).is_err());
        let self_index = root.join("self.crispindex");
        let self_report = execute(&json!({"op":"scan","path":root,"output":self_index})).unwrap();
        assert_eq!(self_report["bytes"], 70);
        assert!(self_report["catalogueFilesSkipped"].as_i64().unwrap() > 0);
        let refreshed =
            execute(&json!({"op":"scan","path":root,"output":self_index,"replace":true})).unwrap();
        assert_eq!(refreshed["bytes"], 70);
    }
    #[cfg(unix)]
    #[test]
    fn self_index_under_an_alias_excludes_its_database_and_journal() {
        use std::os::unix::fs::symlink;
        let (temp, root, _) = scan_fixture();
        let alias = temp.path().join("alias");
        symlink(&root, &alias).unwrap();
        let output = alias.join("inside.crispindex");
        let report = execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        assert_eq!(report["bytes"], 70);
        assert!(report["catalogueFilesSkipped"].as_i64().unwrap() > 0);
        let refreshed =
            execute(&json!({"op":"scan","path":root,"output":output,"replace":true})).unwrap();
        assert_eq!(refreshed["bytes"], 70);
    }
    #[cfg(unix)]
    #[test]
    fn symlinks_and_hardlinks_have_the_declared_semantics() {
        use std::os::unix::fs::symlink;
        let (_temp, root, output) = scan_fixture();
        symlink(&root, root.join("folder/loop")).unwrap();
        symlink(root.join("missing"), root.join("broken")).unwrap();
        std::fs::hard_link(root.join("a"), root.join("a2")).unwrap();
        let report = execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        assert_eq!(report["bytes"], 90);
        assert_eq!(report["linksSkipped"], 2);
        assert_eq!(report["complete"], true);
    }
}

#[cfg(test)]
mod volume_scale_test {
    use super::*;
    #[test]
    #[ignore = "explicit million-row SQLite scale qualification"]
    fn more_than_one_million_entries_remain_queryable() {
        let temp = tempfile::tempdir().unwrap();
        let output = temp.path().join("million.crispindex");
        let started = std::time::Instant::now();
        let count = 1_000_005i64;
        staging(&output,false,&json!({}),|db| {
            create(db,"/synthetic-volume","scale_test")?;
            let mut insert=db.prepare("INSERT INTO entries(path,parent,kind,depth,bytes,files,mtime) VALUES(?1,'',0,1,?2,1,1700000000)")?;
            for n in 0..count {insert.execute(params![format!("file-{n:07}"),n])?;}
            db.execute("UPDATE meta SET visited=?1",[count+1])?;
            Ok(())
        }).unwrap();
        let build_ms = started.elapsed().as_millis();
        let query_start = std::time::Instant::now();
        let result =
            execute(&json!({"op":"query","index":output,"filesOnly":true,"top":3})).unwrap();
        assert_eq!(result["root"]["files"], count);
        assert_eq!(result["root"]["bytes"], count * (count - 1) / 2);
        assert_eq!(result["entries"][0]["bytes"], count - 1);
        assert_eq!(result["entries"].as_array().unwrap().len(), 3);
        assert_eq!(result["complete"], true);
        println!(
            "synthetic_rows={count} build_ms={build_ms} query_ms={} database_bytes={}",
            query_start.elapsed().as_millis(),
            std::fs::metadata(output).unwrap().len()
        );
    }
}

#[cfg(test)]
mod caf_adaptation_tests {
    use super::*;
    #[test]
    fn legacy_zero_sizes_are_unknown_without_invented_bytes() {
        let temp = tempfile::tempdir().unwrap();
        let caf = temp.path().join("old.caf");
        let mut idx = FileIndex::new(PathBuf::from("/legacy"), false);
        idx.save_version = 6;
        idx.add(FileEntry::new(
            PathBuf::from("/legacy/unknown"),
            0,
            1700000000,
        ));
        idx.add(FileEntry::new(
            PathBuf::from("/legacy/known"),
            1024,
            1700000000,
        ));
        caf::write_file(&caf, &idx, 1700000000).unwrap();
        let output = temp.path().join("legacy.crispindex");
        let report = execute(&json!({"op":"import","path":caf,"output":output})).unwrap();
        assert_eq!(report["bytes"], 1024);
        let report = execute(&json!({"op":"query","index":output,"filesOnly":true})).unwrap();
        let rows = report["entries"].as_array().unwrap();
        assert_eq!(rows[0]["bytes"], 1024);
        assert_eq!(rows[1]["bytes"], 0);
        assert_eq!(rows[1]["complete"], false);
        assert!(execute(&json!({"op":"export","index":output,"output":temp.path().join("out.caf"),"allowLossy":true})).is_err());
    }
    #[test]
    fn caf_retains_empty_directory_and_directory_mtime_offline() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("empty.caf");
        let mut idx = FileIndex::new(PathBuf::from("/offline"), false);
        idx.directories
            .push((PathBuf::from("/offline/empty"), 1700000007));
        idx.directories
            .push((PathBuf::from("/offline/empty/nested"), 1700000009));
        caf::write_file(&path, &idx, 1700000000).unwrap();
        let mut loaded = caf::read_file(&path).unwrap().directories;
        loaded.sort();
        assert_eq!(loaded, idx.directories);
    }
}

#[cfg(test)]
mod gui_contract_tests {
    use super::*;
    fn seed() -> (tempfile::TempDir, PathBuf, PathBuf, Value) {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("root");
        std::fs::create_dir(&root).unwrap();
        std::fs::create_dir(root.join("empty")).unwrap();
        for (name, size) in [("a.txt", 1), ("b.txt", 2), ("c.bin", 3), ("d.bin", 4)] {
            std::fs::write(root.join(name), vec![0; size]).unwrap();
        }
        let output = tmp.path().join("index.crispindex");
        let info = execute(&json!({"op":"scan","path":root,"output":output})).unwrap();
        (tmp, root, output, info)
    }
    #[test]
    fn paged_browsing_filters_and_snapshot_copy_are_complete() {
        let (tmp, _root, path, info) = seed();
        let first =
            execute(&json!({"op":"query","index":path,"order":"name","top":2,"countMatches":true}))
                .unwrap();
        assert_eq!(first["totalMatches"], 5);
        assert_eq!(first["hasMore"], true);
        assert_eq!(first["entries"][0]["relativePath"], "empty");
        let second=execute(&json!({"op":"query","index":path,"order":"name","top":2,"offset":2,"countMatches":true})).unwrap();
        assert_eq!(second["entries"][0]["relativePath"], "b.txt");
        let filter=execute(&json!({"op":"query","index":path,"filesOnly":true,"extension":".txt","minBytes":2,"countMatches":true})).unwrap();
        assert_eq!(filter["totalMatches"], 1);
        assert_eq!(filter["entries"][0]["relativePath"], "b.txt");
        let exact = execute(&json!({"op":"query","index":path,"recursive":true,"exactPath":"c.bin","countMatches":true})).unwrap();
        assert_eq!(exact["totalMatches"], 1);
        assert_eq!(exact["entries"][0]["relativePath"], "c.bin");
        let copy = tmp.path().join("copy.crispindex");
        execute(&json!({"op":"copy","index":path,"output":copy,"expectedCatalogueId":info["catalogueId"]})).unwrap();
        let copied = execute(&json!({"op":"validate","index":copy})).unwrap();
        assert_eq!(copied["bytes"], 10);
        assert_eq!(copied["catalogueId"], info["catalogueId"]);
    }
    #[test]
    fn changed_catalogue_and_wrong_refresh_root_are_refused() {
        let (tmp, root, path, info) = seed();
        assert!(execute(
            &json!({"op":"scan","path":root,"output":path,"replace":true,"expectedRoot":"/other"})
        )
        .is_err());
        execute(&json!({"op":"scan","path":root,"output":path,"replace":true})).unwrap();
        assert!(execute(
            &json!({"op":"query","index":path,"expectedCatalogueId":info["catalogueId"]})
        )
        .is_err());
        assert!(execute(&json!({"op":"export","index":path,"output":tmp.path().join("bad.caf"),"expectedCatalogueId":info["catalogueId"]})).is_err());
    }
    #[test]
    fn cancellation_before_start_and_during_aggregation_preserves_output() {
        let (_tmp, root, path, _info) = seed();
        let old = std::fs::read(&path).unwrap();
        execute(&json!({"op":"cancel","jobId":"cancel-before-start"})).unwrap();
        assert!(execute(&json!({"op":"scan","path":root,"output":path,"replace":true,"jobId":"cancel-before-start"})).is_err());
        assert_eq!(std::fs::read(&path).unwrap(), old);
        let request = json!({"jobId":"cancel-aggregate"});
        jobs::begin(&request).unwrap();
        let result = staging(&path, true, &request, |db| {
            create(db, "/example", "test")?;
            jobs::cancel(&request)?;
            Ok(())
        });
        assert!(result.is_err());
        jobs::finish(&request);
        assert_eq!(std::fs::read(&path).unwrap(), old);
    }
    #[test]
    fn version_one_catalogues_remain_readable() {
        let (_tmp, _root, path, _info) = seed();
        let db = Connection::open(&path).unwrap();
        db.execute("UPDATE meta SET version=1", []).unwrap();
        drop(db);
        let info = execute(&json!({"op":"validate","index":path})).unwrap();
        assert_eq!(info["schemaVersion"], 1);
        assert!(info["catalogueId"].as_str().unwrap().starts_with("legacy-"));
    }
    #[test]
    fn caf_read_and_write_are_cooperatively_cancellable() {
        let (tmp, _root, path, _) = seed();
        let output = tmp.path().join("format.caf");
        execute(&json!({"op":"export","index":path,"output":output})).unwrap();
        assert!(caf::read_file_cancellable(&output, &|| true).is_err());
        let index = caf::read_file(&output).unwrap();
        let old = std::fs::read(&output).unwrap();
        assert!(caf::write_file_cancellable(&output, &index, 1700000000, &|| true).is_err());
        assert_eq!(std::fs::read(&output).unwrap(), old);
    }
}
