module lottery

import context

fn draws(ctx context.Context, l Lottery, n int) int {
	mut wins := 0
	for _ in 0 .. n {
		if l.draw(ctx) {
			wins++
		}
	}
	return wins
}

fn test_odds_decide_how_often_a_draw_wins() {
	ctx := context.background()
	assert draws(ctx, odds(0, 100), 1000) == 0
	assert draws(ctx, odds(1, 1), 1000) == 1000
	assert draws(ctx, odds(1, 0), 1000) == 0
	wins := draws(ctx, odds(1, 2), 2000)
	assert wins > 800 && wins < 1200
}

fn test_results_decide_draws_in_tests() {
	ctx := with_results(context.background(), always_win)
	assert draws(ctx, odds(0, 100), 10) == 10
	lose := with_results(context.background(), always_lose)
	assert draws(lose, odds(1, 1), 10) == 0
	fixed := with_results(context.background(), fix(true, false, true))
	assert odds(0, 1).draw(fixed)
	assert !odds(1, 1).draw(fixed)
	assert odds(0, 1).draw(fixed)
	// Then chance decides.
	assert !odds(0, 1).draw(fixed)
}
