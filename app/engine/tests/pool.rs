//! Needs the PoB checkout this crate lives in, and LuaJIT (PoB's own `runtime/lua51.dll` on Windows).

use pob_engine::{find_pob_root, NodePower, Pool, PoolConfig, PowerOptions};
use serde_json::json;
use std::path::PathBuf;

fn start(engines: usize, in_process: bool) -> (Pool, PathBuf) {
    let root = find_pob_root(None).expect("the PoB checkout");
    let fixture = root.join("spec").join("System").join("fixtures").join("Engine").join("witch61.xml");
    let mut config = PoolConfig::new(&root);
    config.engines = engines;
    config.pin = false;
    config.in_process = in_process;
    // A test program can't act as an engine process; the pob-engine program can
    config.worker_exe = Some(PathBuf::from(env!("CARGO_BIN_EXE_pob-engine")));
    (Pool::start(config).expect("the pool starts"), fixture)
}

fn power(pool: &Pool, stat: Option<&str>, max_depth: Option<u32>) -> NodePower {
    pool.node_power(&PowerOptions { stat: stat.map(str::to_string), max_depth }).expect("node power")
}

/// One test, because each start costs seconds. The reference is one engine as a thread of
/// this process; the pool under test is three engine processes.
#[test]
fn several_engines_give_the_numbers_of_one() {
    let (one, fixture) = start(1, true);
    let summary = one.load_build_file(&fixture).expect("the build loads");
    assert_eq!(summary["className"], "Witch");
    assert_eq!(summary["level"], 61);
    assert!(summary["stats"]["CombinedDPS"].as_f64().unwrap() > 0.0);

    let (three, _) = start(3, false);
    assert_eq!(three.len(), 3);
    assert_eq!(three.load_build_file(&fixture).expect("the build loads"), summary);

    // A single stat near the tree: includes path power
    let expected = power(&one, Some("Life"), Some(3));
    let split = power(&three, Some("Life"), Some(3));
    assert!(expected.nodes.len() > 1000);
    assert_eq!(expected.nodes, split.nodes);
    assert_eq!(expected.power_max, split.power_max);
    assert!(split.nodes.iter().any(|node| node.path_power.is_some_and(|gain| gain > 0.0)));
    assert_eq!(split.timing.engines.len(), 3);

    // The combined offence/defence view over the whole tree
    let expected = power(&one, None, None);
    let split = power(&three, None, None);
    assert_eq!(expected.nodes, split.nodes);
    assert_eq!(expected.power_max, split.power_max);
    assert!(split.power_max.offence > 0.0);

    // The engines stay usable: idle collection, then the same answer again
    assert!(three.collect_garbage().expect("garbage collection") > 100.0);
    assert_eq!(power(&three, Some("Life"), Some(3)).nodes, power(&one, Some("Life"), Some(3)).nodes);

    // An edit reaches every engine: the pool then gives the numbers of one engine with the same edit
    let tree = one.request(0, &json!({ "cmd": "tree" })).expect("the tree");
    let target = tree["state"]["reach"].as_array().expect("reachable nodes").iter().find(|entry| entry[1] == 2).expect("a node two points away")[0].clone();
    let alloc = json!({ "cmd": "tree.alloc", "id": target });
    let edited = one.edit(&alloc).expect("one engine allocates");
    let split = three.edit(&alloc).expect("three engines allocate");
    assert_eq!(edited["summary"], split["summary"]);
    assert_eq!(edited["state"], split["state"]);
    assert_eq!(split["summary"]["allocatedNodes"].as_u64(), summary["allocatedNodes"].as_u64().map(|count| count + 2));
    assert_eq!(power(&one, Some("Life"), Some(2)).nodes, power(&three, Some("Life"), Some(2)).nodes);

    // An edit PoB refuses is an error and changes nothing, and undo brings the build back
    assert!(three.edit(&alloc).unwrap_err().to_string().contains("already allocated"));
    assert_eq!(three.request(2, &json!({ "cmd": "tree.state" })).expect("the state")["state"], split["state"]);
    assert_eq!(three.edit(&json!({ "cmd": "tree.undo" })).expect("undo")["summary"], summary);
    assert_eq!(one.edit(&json!({ "cmd": "tree.undo" })).expect("undo")["summary"], summary);

    // A refused request is an error, and the engine carries on
    let refused = three.request(1, &serde_json::json!({ "cmd": "power.plan", "slices": 2, "stat": "NoSuchStat" }));
    assert!(refused.unwrap_err().to_string().contains("unknown power stat"));
    assert!(three.request(1, &serde_json::json!({ "cmd": "summary" })).is_ok());
    assert!(three.request(7, &serde_json::json!({ "cmd": "summary" })).is_err());
}

#[test]
fn a_pool_that_cannot_start_says_why() {
    let root = find_pob_root(None).expect("the PoB checkout");
    let mut config = PoolConfig::new(root.join("spec"));
    config.engines = 1;
    let error = Pool::start(config).err().expect("no PoB there").to_string();
    assert!(error.contains("Boot.lua"), "{error}");

    let mut config = PoolConfig::new(&root);
    config.engines = 1;
    config.worker_exe = Some(root.join("no-such-program.exe"));
    let error = Pool::start(config).err().expect("no such program").to_string();
    assert!(error.contains("can't start"), "{error}");
}
