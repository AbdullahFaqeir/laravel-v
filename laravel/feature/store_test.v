module feature

import context
import sync

fn test_the_first_add_wins_and_later_adds_return_it() {
	mut store := new_memory_store()
	ctx := context.background()
	mut wg := sync.new_waitgroup()
	mut earlier := []string{len: 8}
	mut added := []bool{len: 8}
	for i in 0 .. 8 {
		wg.add(1)
		spawn fn [mut store, ctx, mut earlier, mut added, mut wg, i] () {
			defer {
				wg.done()
			}
			value, ok := store.add(ctx, 'new_api', 'User|1', '"color-${rune(`a` + i)}"') or {
				panic(err)
			}
			earlier[i] = value
			added[i] = ok
		}()
	}
	wg.wait()
	stored := store.get(ctx, ['new_api'], ['User|1'])!
	kept := stored[pair('new_api', 'User|1')] or { '' }
	assert added.filter(it).len == 1
	for i, value in earlier {
		if !added[i] {
			assert value == kept
		}
	}
}

fn test_stores_read_write_and_delete_by_feature_and_scope() {
	mut store := Store(new_memory_store())
	ctx := context.background()
	store.set(ctx, 'new_api', 'User|1', 'true')!
	store.set(ctx, 'new_api', 'User|2', 'false')!
	store.set(ctx, 'new_api', 'User|1', '"replaced"')!
	store.set(ctx, 'purchase-button', 'User|1', '"tart-orange"')!
	store.set(ctx, 'billing_v2', 'Team|1', 'true')!
	assert store.get(ctx, ['new_api', 'purchase-button'], ['User|1', 'User|2', 'User|3'])! == {
		pair('new_api', 'User|1'):         '"replaced"'
		pair('new_api', 'User|2'):         'false'
		pair('purchase-button', 'User|1'): '"tart-orange"'
	}
	store.update_all(ctx, 'new_api', 'true')!
	store.forget(ctx, 'purchase-button', 'User|1')!
	assert store.get(ctx, ['new_api', 'purchase-button'], ['User|1', 'User|2', 'User|3'])! == {
		pair('new_api', 'User|1'): 'true'
		pair('new_api', 'User|2'): 'true'
	}
	mut names := store.names(ctx)!
	names.sort()
	assert names == ['billing_v2', 'new_api']
	store.purge(ctx, [])!
	store.purge(ctx, ['new_api'])!
	assert store.names(ctx)! == ['billing_v2']
}
