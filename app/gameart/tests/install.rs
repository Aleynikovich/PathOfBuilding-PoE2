//! Against the real game, where this PC has it installed; each test passes without doing anything elsewhere.

use pob_gameart::{find_install, Library};
use std::path::PathBuf;

/// The install and a cache folder of the test's own, emptied; None without an install.
fn open(name: &str) -> Option<Library> {
    let install = find_install().ok()?;
    let cache = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("target").join("gameart-tests").join(format!("install-{name}"));
    let _ = std::fs::remove_dir_all(&cache);
    Some(Library::open(&install.dir, &cache).expect("the install was found, so it opens"))
}

#[test]
fn item_art_and_skill_icons_have_their_sizes() {
    let Some(library) = open("sizes") else { return };
    let paths = ["art/2ditems/weapons/twohandweapons/warstaves/warstaff10.dds", "Art/2DArt/SkillIcons/SorceressArc.dds", "art/2ditems/no such thing.dds"];
    assert_eq!(library.resolve(&paths).unwrap(), vec![true, true, false]);
    let staff = library.picture(paths[0]).unwrap().unwrap();
    assert_eq!((staff.width, staff.height), (108, 420));
    let icon = library.picture(paths[1]).unwrap().unwrap();
    assert_eq!((icon.width, icon.height), (64, 64));
    assert_eq!(library.picture(paths[2]).unwrap(), None);
    // As PNG, made once and then read from the cache
    let png = library.picture_png(paths[1]).unwrap().unwrap();
    assert_eq!(library.picture_png(paths[1]).unwrap().unwrap(), png);
}

#[test]
fn a_flask_is_one_picture() {
    let Some(library) = open("flask") else { return };
    let flask = library.picture("Art/2DItems/Flasks/Basetypes/FlaskLife07.dds").unwrap().unwrap();
    // One flask standing up, not the strip of three layers it is stored as
    assert_eq!((flask.width, flask.height), (105, 212));
    // Its liquid is red where the glass shows it
    let middle = ((106 * flask.width + flask.width / 2) * 4) as usize;
    let [r, g, b, a] = [flask.rgba[middle], flask.rgba[middle + 1], flask.rgba[middle + 2], flask.rgba[middle + 3]];
    assert!(a == 255 && r > 2 * g.max(b), "{:?}", [r, g, b, a]);
    // A charm is a plain picture
    let charm = library.picture("Art/2DItems/Charms/Basetypes/ThawingCharm.dds").unwrap().unwrap();
    assert_eq!((charm.width, charm.height), (108, 108));
}

#[test]
fn a_table_extracts() {
    let Some(library) = open("tables") else { return };
    let tables = library.extract_tables(&["baseitemtypes", "itemvisualidentity", "nosuchtable"]).unwrap();
    assert_eq!(tables.missing, vec!["nosuchtable".to_string()]);
    let bytes = std::fs::read(tables.dir.join("baseitemtypes.datc64")).unwrap();
    let rows = u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    assert!((1000..100_000).contains(&rows), "{rows} rows");
    // The rows are followed by the table's variable data, which starts with eight 0xBB bytes
    assert!(bytes.windows(8).any(|window| window == [0xBB; 8]));
    // Extracted before: kept as it is
    let again = library.extract_tables(&["baseitemtypes"]).unwrap();
    assert_eq!(std::fs::read(again.dir.join("baseitemtypes.datc64")).unwrap(), bytes);
}
