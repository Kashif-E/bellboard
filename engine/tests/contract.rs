//! Both sides of the window have to read the samples in `contract/` the same way.

use bellboard_engine::protocol::{Command, Event};
use serde_json::Value;

fn survives<T: serde::Serialize + serde::de::DeserializeOwned>(text: &str) -> usize {
    let samples: Vec<Value> = serde_json::from_str(text).unwrap();
    for sample in &samples {
        let read: T = serde_json::from_value(sample.clone()).unwrap_or_else(|err| panic!("{err} in {sample:#}"));
        assert_eq!(serde_json::to_value(read).unwrap(), *sample);
    }
    samples.len()
}

#[test]
fn commands_survive_the_round_trip() {
    assert_eq!(survives::<Command>(include_str!("../../contract/commands.json")), 27);
}

#[test]
fn events_survive_the_round_trip() {
    assert_eq!(survives::<Event>(include_str!("../../contract/events.json")), 14);
}
