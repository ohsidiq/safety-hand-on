-- 0027_readiness_analytics.sql: M4.4b Dashboard WRR (API-012 bagian 4, API-014 bagian 4, PB-020, B-03, B-30).
-- - app.readiness_summary: agregat kesiapan dalam scope pemanggil, termasuk Executive (readiness.read LIMITED =
--   agregat tanpa nama). worker_ready_rate = ready / pekerja aktif (B-03); not_ready hanya status NOT_READY
--   (RDY-API-005); conditional dilaporkan terpisah. Dapat dikelompokkan per Site, Job Position, atau Departemen.
-- - app.readiness_failing_types: jenis syarat wajib yang belum terpenuhi untuk daftar tindak lanjut, tanpa nama syarat
--   atau detail medis (MEDICAL hanya disebut jenisnya, setara "Syarat Medical belum terpenuhi" PB-009).
-- Scope: organisasi (readiness.read pada scope perusahaan, FULL/TEAM/LIMITED), Site (FULL/TEAM/LIMITED pada Site), atau
-- anggota tim (TEAM). Pemegang SELF saja tidak mendapat agregat.

create function app.readiness_scope_worker(p_worker uuid, p_site uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from app.my_permissions() mp
                  where mp.permission_code = 'readiness.read' and mp.constraint_level in ('FULL', 'TEAM', 'LIMITED')
                    and (mp.scope_type = 'ORGANIZATION' or (mp.scope_type = 'SITE' and mp.scope_id = p_site)))
      or p_worker = any (app.permitted_team_workers('readiness.read'))
$$;
revoke execute on function app.readiness_scope_worker(uuid, uuid) from public;

create function app.readiness_summary(p_site uuid default null, p_group text default 'NONE')
returns table (group_id uuid, group_name text, active_workers int, evaluated int, ready int, conditional int, not_ready int,
               expiring_30 int)
language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if p_group not in ('NONE', 'SITE', 'JOB_POSITION', 'DEPARTMENT') then
    raise exception 'VALIDATION_ERROR: group_by tidak dikenal' using errcode = '22023';
  end if;
  return query
    with w as (
      select wk.id, wk.site_id, wk.job_position_id, wk.department_id, rc.status, rc.snapshot_id
        from worker wk left join readiness_current rc on rc.worker_id = wk.id
       where wk.organization_id = app.current_org() and wk.deleted_at is null and wk.worker_status = 'ACTIVE'
         and (p_site is null or wk.site_id = p_site)
         and app.readiness_scope_worker(wk.id, wk.site_id)
    ), g as (
      select case p_group when 'SITE' then w.site_id when 'JOB_POSITION' then w.job_position_id
                          when 'DEPARTMENT' then w.department_id end as gid, w.*
        from w
    )
    select g.gid,
           case p_group when 'SITE' then (select s.name from site s where s.id = g.gid)
                        when 'JOB_POSITION' then (select jp.name from job_position jp where jp.id = g.gid)
                        when 'DEPARTMENT' then (select d.name from department d where d.id = g.gid) end,
           count(*)::int,
           count(g.status)::int,
           count(*) filter (where g.status = 'READY')::int,
           count(*) filter (where g.status = 'CONDITIONAL')::int,
           count(*) filter (where g.status = 'NOT_READY')::int,
           coalesce(sum((select count(*) from readiness_snapshot_item i
                          where i.snapshot_id = g.snapshot_id and i.is_mandatory
                            and i.requirement_status in ('VALID', 'EXPIRING_SOON', 'RESTRICTED')
                            and i.expiry_date between (now() at time zone 'Asia/Jakarta')::date
                                                  and (now() at time zone 'Asia/Jakarta')::date + 30)), 0)::int
      from g
     group by g.gid
     order by 2 nulls last;
end $$;
revoke execute on function app.readiness_summary(uuid, text) from public;
grant execute on function app.readiness_summary(uuid, text) to app_authenticated;

create function app.readiness_failing_types(p_snapshot uuid) returns text[]
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(distinct i.item_type order by i.item_type), '{}'::text[])
    from readiness_snapshot rs join readiness_snapshot_item i on i.snapshot_id = rs.id
   where rs.id = p_snapshot and rs.organization_id = app.current_org()
     and app.readiness_scope_worker(rs.worker_id, rs.site_id)
     and i.is_mandatory and i.requirement_status not in ('VALID', 'EXPIRING_SOON', 'RESTRICTED')
$$;
revoke execute on function app.readiness_failing_types(uuid) from public;
grant execute on function app.readiness_failing_types(uuid) to app_authenticated;
