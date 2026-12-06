module workflowtest

import context
import laravel.workflow

fn test_the_memory_store_keeps_the_contract() {
	mut store := workflow.new_memory_store()
	store_contract(context.background(), mut store)
}
