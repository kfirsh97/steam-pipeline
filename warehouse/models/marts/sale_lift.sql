-- How much each sale added, net of what happened to every game anyway (difference-in-differences).
-- One row per sale whose start was seen.
--
--   lift_pct            the game itself: first sale week (up to 7 discounted days) against the 7 days before
--   control_change_pct  the median change, on exactly the same dates, of games that were not on sale at all
--   sale_lift_pct       lift_pct - control_change_pct: what the sale added beyond weekends, holidays and the season
--
-- Only full days count (20+ usable hours). A sale needs at least 5 days before and 3 discounted days to get a row,
-- so a sale that started yesterday appears once it has 3 days. A control game must be collected on a full day and
-- not on sale on every one of the sale's dates; a game with unknown store data (on_sale NULL) is not a control.
with days as (
    select appid, collected_on, on_sale, avg_players, full_day
    from {{ ref('dashboard_game_daily') }}
),

sales as (
    select distinct appid, name, sale_start, sale_discount_pct
    from {{ ref('sale_effect') }}
),

-- the dates each sale is measured on: full days before it, and full discounted days in its first week
sale_days as (
    select
        s.appid,
        s.sale_start,
        d.collected_on,
        if(d.collected_on < s.sale_start, 'before', 'during') as period,
        d.avg_players
    from sales as s
    join days as d on d.appid = s.appid
    where d.full_day
        and (
            d.collected_on between date_sub(s.sale_start, interval 7 day) and date_sub(s.sale_start, interval 1 day)
            or (d.collected_on between s.sale_start and date_add(s.sale_start, interval 6 day) and d.on_sale)
        )
),

game as (
    select
        appid,
        sale_start,
        avg(if(period = 'before', avg_players, null)) as players_before,
        avg(if(period = 'during', avg_players, null)) as players_during,
        countif(period = 'before') as days_before,
        countif(period = 'during') as days_during
    from sale_days
    group by appid, sale_start
),

-- every other game on the same dates
control_days as (
    select
        sd.appid,
        sd.sale_start,
        d.appid as control_appid,
        sd.period,
        d.avg_players,
        d.full_day and d.on_sale = false as usable
    from sale_days as sd
    join days as d on d.collected_on = sd.collected_on and d.appid != sd.appid
),

controls as (
    select
        c.appid,
        c.sale_start,
        c.control_appid,
        safe_divide(avg(if(c.period = 'during', c.avg_players, null)),
                    avg(if(c.period = 'before', c.avg_players, null))) - 1 as change
    from control_days as c
    join game as g on g.appid = c.appid and g.sale_start = c.sale_start
    group by c.appid, c.sale_start, c.control_appid, g.days_before, g.days_during
    -- present, full and not on sale on every date the sale is measured on
    having countif(c.usable) = g.days_before + g.days_during
),

control_median as (
    select
        appid,
        sale_start,
        approx_quantiles(change, 2)[offset(1)] as control_change,
        count(*) as control_games
    from controls
    group by appid, sale_start
)

select
    s.appid,
    s.name,
    s.sale_start,
    s.sale_discount_pct,
    g.days_before,
    g.days_during,
    round(g.players_before) as players_before,
    round(g.players_during) as players_during,
    round(100 * (g.players_during / g.players_before - 1), 1) as lift_pct,
    round(100 * c.control_change, 1) as control_change_pct,
    round(100 * (g.players_during / g.players_before - 1 - c.control_change), 1) as sale_lift_pct,
    c.control_games
from sales as s
join game as g on g.appid = s.appid and g.sale_start = s.sale_start
join control_median as c on c.appid = s.appid and c.sale_start = s.sale_start
where g.days_before >= 5 and g.days_during >= 3 and g.players_before > 0
