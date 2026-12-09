//! pob-app: the fork's own window for Path of Building (PoE2).
//!
//! The window is a web page (`app/src/`). Everything it shows comes from PoB's own Lua code,
//! running in the engine pool (`app/engine/`); this program only passes requests along.

// No console window next to the app's window in release builds
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod art;
mod builds;
mod session;

use session::{Edited, Opened, Power, Shared, Status};
use std::path::PathBuf;
use std::sync::Arc;
use tauri::{Emitter, Manager, State};

/// The event that tells the window the engines have started, or why they didn't.
const STATUS_EVENT: &str = "engine-status";

/// Engine work takes from milliseconds to seconds: keep it off the threads that serve the window.
async fn blocking<T, F>(shared: &State<'_, Arc<Shared>>, work: F) -> Result<T, String>
where
    T: Send + 'static,
    F: FnOnce(&Shared) -> pob_engine::Result<T> + Send + 'static,
{
    let shared = shared.inner().clone();
    tauri::async_runtime::spawn_blocking(move || work(&shared))
        .await
        .map_err(|error| format!("the request stopped unexpectedly: {error}"))?
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn status(shared: State<'_, Arc<Shared>>) -> Status {
    shared.status()
}

#[derive(serde::Serialize)]
struct BuildList {
    builds: Vec<builds::BuildEntry>,
    /// The folders that were searched, to tell the user where to put builds.
    folders: Vec<String>,
}

#[tauri::command]
async fn list_builds(app: tauri::AppHandle, shared: State<'_, Arc<Shared>>) -> Result<BuildList, String> {
    let documents = app.path().document_dir().ok();
    blocking(&shared, move |shared| {
        let (builds, folders) = builds::list(shared.pob_root().as_deref(), documents.as_deref());
        Ok(BuildList { builds, folders })
    })
    .await
}

#[tauri::command]
async fn open_build(shared: State<'_, Arc<Shared>>, path: String) -> Result<Opened, String> {
    blocking(&shared, move |shared| shared.open_file(&PathBuf::from(path))).await
}

#[tauri::command]
async fn import_code(shared: State<'_, Arc<Shared>>, code: String) -> Result<Opened, String> {
    blocking(&shared, move |shared| shared.open_code(&code)).await
}

#[tauri::command]
async fn reload_build(shared: State<'_, Arc<Shared>>) -> Result<Edited, String> {
    blocking(&shared, |shared| shared.reload()).await
}

#[tauri::command]
async fn save_build(shared: State<'_, Arc<Shared>>, path: String) -> Result<String, String> {
    blocking(&shared, move |shared| shared.save_copy(&PathBuf::from(path))).await
}

#[tauri::command]
async fn edit_tree(shared: State<'_, Arc<Shared>>, op: String, id: Option<u64>, attribute: Option<String>) -> Result<Edited, String> {
    blocking(&shared, move |shared| shared.edit(&op, id, attribute)).await
}

#[tauri::command]
async fn node_power(shared: State<'_, Arc<Shared>>, stat: Option<String>, max_depth: Option<u32>, ticket: u64) -> Result<Option<Power>, String> {
    blocking(&shared, move |shared| shared.node_power(stat, max_depth, ticket)).await
}

/// What allocating (or deallocating) a node would change, without doing it.
#[tauri::command]
async fn preview_node(shared: State<'_, Arc<Shared>>, id: u64) -> Result<serde_json::Value, String> {
    blocking(&shared, move |shared| shared.preview_node(id)).await
}

#[tauri::command]
async fn set_main_skill(shared: State<'_, Arc<Shared>>, index: u32) -> Result<Edited, String> {
    blocking(&shared, move |shared| shared.set_main_skill(index)).await
}

#[tauri::command]
async fn set_config(shared: State<'_, Arc<Shared>>, var: String, value: serde_json::Value) -> Result<Edited, String> {
    blocking(&shared, move |shared| shared.set_config(&var, value)).await
}

/// One file of the passive tree's artwork, ready for the graphics card (see art.rs).
#[tauri::command]
async fn tree_art(shared: State<'_, Arc<Shared>>, version: String, file: String) -> Result<tauri::ipc::Response, String> {
    let root = shared.pob_root().ok_or_else(|| "PoB hasn't been found yet".to_string())?;
    let bytes = tauri::async_runtime::spawn_blocking(move || art::read(&root, &version, &file))
        .await
        .map_err(|e| e.to_string())?
        .map_err(|e| e.to_string())?;
    Ok(tauri::ipc::Response::new(bytes))
}

fn main() {
    // Every engine of the pool is this same program, started again as an engine
    pob_engine::run_worker_if_requested();

    let shared = Arc::new(Shared::new());
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(shared.clone())
        .setup(move |app| {
            // PoB takes a few seconds to load in every engine; the window opens meanwhile
            let handle = app.handle().clone();
            std::thread::Builder::new().name("start-engines".to_string()).spawn(move || {
                let status = shared.start_engines();
                let _ = handle.emit(STATUS_EVENT, status);
            })?;
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![status, list_builds, open_build, import_code, reload_build, save_build, edit_tree, node_power, tree_art, set_main_skill, set_config, preview_node])
        .run(tauri::generate_context!())
        .expect("the window couldn't be opened");
}
