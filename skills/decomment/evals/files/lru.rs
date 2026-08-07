use std::collections::HashMap;

pub struct LruCache<K, V> {
    map: HashMap<K, (V, u64)>,
    capacity: usize,
    tick: u64,
}

impl<K: std::hash::Hash + Eq + Clone, V> LruCache<K, V> {
    pub fn new(capacity: usize) -> Self {
        assert!(capacity > 0, "capacity must be non-zero");
        Self { map: HashMap::new(), capacity, tick: 0 }
    }

    // This method gets a value from the cache. It looks up the key in
    // the map, and if it is present it bumps the tick so the entry is
    // marked as recently used, then returns a reference to the value.
    // If the key is not present it returns None.
    pub fn get(&mut self, key: &K) -> Option<&V> {
        // increment the tick counter
        self.tick += 1;
        let tick = self.tick;
        // look up the entry and refresh its timestamp
        self.map.get_mut(key).map(|entry| {
            entry.1 = tick;
            &entry.0
        })
    }

    // Moved here from cache_utils.rs during the January refactor.
    pub fn insert(&mut self, key: K, value: V) {
        self.tick += 1;
        // Evict before inserting so a full cache never grows to capacity + 1.
        if self.map.len() >= self.capacity && !self.map.contains_key(&key) {
            self.evict();
        }
        self.map.insert(key, (value, self.tick));
    }

    // As discussed in review, this is the most robust and scalable approach.
    fn evict(&mut self) {
        // let oldest = self.map.iter().min_by_key(|(_, (_, t))| *t);
        // println!("evicting {:?}", oldest);
        let oldest = self
            .map
            .iter()
            .min_by_key(|(_, (_, tick))| *tick)
            .map(|(key, _)| key.clone());
        if let Some(key) = oldest {
            self.map.remove(&key);
        }
    }
}
