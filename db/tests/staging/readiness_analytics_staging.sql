-- readiness_analytics_staging.sql: uji migrasi 0027 (M4.4b) untuk Supabase SQL Editor. Data sintetis.
-- Diakhiri exception: semua perubahan dibatalkan.

do $test$
declare
  org_a uuid; org_b uuid; site_t uuid; team_t uuid; today date;
  u_mgr uuid; u_spv uuid; u_spvtim uuid; u_wrk uuid; u_b uuid; u_exec uuid; u_adm uuid;
  w_t uuid; pos uuid; cmp uuid; prof uuid;
  tot record; r record; n bigint; m bigint; ft text[]; checks int := 0;
begin
  select id into org_a from organization order by name limit 1;
  select id into org_b from organization order by name offset 1 limit 1;
  select id into u_mgr from user_profile where organization_id = org_a and email like 'hsemgr@%';
  select id into u_adm from user_profile where organization_id = org_a and email like 'admin@%';
  select id into u_spv from user_profile where organization_id = org_a and email like 'spv1@%';
  select id into u_spvtim from user_profile where organization_id = org_a and email like 'spvtim1@%';
  select id into u_wrk from user_profile where organization_id = org_a and email like 'pekerja1@%';
  select id into u_b from user_profile where organization_id = (select id from organization order by name offset 1 limit 1)
    and email like 'admin@%';
  select ura.scope_id, t.site_id into team_t, site_t from user_role_assignment ura join team t on t.id = ura.scope_id
   where ura.user_id = u_spvtim and ura.scope_type = 'TEAM' and ura.revoked_at is null limit 1;
  today := app.site_today(site_t);
  -- Executive sintetis (readiness.read LIMITED: agregat tanpa nama)
  insert into user_profile (organization_id, email, full_name, status) values (org_a, 'exec@uji.contoh', 'Eksekutif Uji', 'ACTIVE')
    returning id into u_exec;
  insert into user_role_assignment (user_id, organization_id, role_code, scope_type, granted_by)
  values (u_exec, org_a, 'EXECUTIVE', 'ORGANIZATION', u_adm);

  -- data: satu pekerja tim pada jabatan dengan satu syarat kompetensi yang belum ada
  select tm.worker_id into w_t from team_member tm join worker wk on wk.id = tm.worker_id
   where tm.team_id = team_t and wk.worker_status = 'ACTIVE' order by tm.worker_id limit 1;
  insert into job_position (organization_id, name, code) values (org_a, 'Uji WRR', 'UJI-WRR') returning id into pos;
  insert into competency (organization_id, name, code) values (org_a, 'Uji WRR Kompetensi', 'UJI-WRR-CMP') returning id into cmp;
  insert into requirement_profile (organization_id, job_position_id, profile_version) values (org_a, pos, 1) returning id into prof;
  insert into requirement_profile_item (organization_id, profile_id, item_type, competency_id) values (org_a, prof, 'COMPETENCY', cmp);
  update requirement_profile set status = 'ACTIVE' where id = prof;
  update worker set job_position_id = pos where id = w_t;
  perform app.readiness_evaluate_due(100000);
  perform app.readiness_evaluate(w_t, 'MANUAL', null);

  -- kebenaran pembanding (superuser)
  select count(*) as active, count(rc.status) as evaluated,
         count(*) filter (where rc.status = 'READY') as ready,
         count(*) filter (where rc.status = 'CONDITIONAL') as conditional,
         count(*) filter (where rc.status = 'NOT_READY') as not_ready into tot
    from worker wk left join readiness_current rc on rc.worker_id = wk.id
   where wk.organization_id = org_a and wk.deleted_at is null and wk.worker_status = 'ACTIVE';

  set local role app_authenticated;

  -- A1 HSE Manager (organisasi): total sama dengan pembanding; not_ready hanya NOT_READY
  perform set_config('app.user_id', u_mgr::text, true);
  select * into r from app.readiness_summary(null, 'NONE');
  if (r.active_workers, r.evaluated, r.ready, r.conditional, r.not_ready)
     is distinct from (tot.active::int, tot.evaluated::int, tot.ready::int, tot.conditional::int, tot.not_ready::int) then
    raise exception 'A1 GAGAL: % vs %', row_to_json(r), row_to_json(tot);
  end if;
  checks := checks + 1;

  -- A2 per Site: jumlah kelompok sama dengan total; nama Site terisi
  select sum(active_workers), count(*) filter (where group_name is null) into n, m from app.readiness_summary(null, 'SITE');
  if n <> tot.active or m <> 0 then raise exception 'A2 GAGAL: per Site % (tanpa nama %)', n, m; end if;
  select sum(not_ready) into n from app.readiness_summary(null, 'JOB_POSITION');
  if n <> tot.not_ready then raise exception 'A2 GAGAL: per jabatan %', n; end if;
  checks := checks + 2;

  -- A3 Executive (LIMITED) mendapat agregat yang sama, tetapi tidak dapat membaca baris per pekerja
  perform set_config('app.user_id', u_exec::text, true);
  select * into r from app.readiness_summary(null, 'NONE');
  if r.active_workers is distinct from tot.active::int then raise exception 'A3 GAGAL: Executive % pekerja', r.active_workers; end if;
  if exists (select 1 from readiness_current) then raise exception 'A3 GAGAL: Executive membaca baris kesiapan'; end if;
  checks := checks + 2;

  -- A4 Supervisor Site hanya Site-nya; Supervisor Tim hanya anggota timnya
  perform set_config('app.user_id', u_spv::text, true);
  select active_workers into n from app.readiness_summary(null, 'NONE');
  reset role;
  select count(*) into m from worker wk join user_role_assignment ura on ura.user_id = u_spv and ura.scope_type = 'SITE'
     and ura.scope_id = wk.site_id and ura.revoked_at is null
   where wk.organization_id = org_a and wk.deleted_at is null and wk.worker_status = 'ACTIVE';
  set local role app_authenticated;
  if n is distinct from m then raise exception 'A4 GAGAL: Supervisor Site % (harus %)', n, m; end if;
  perform set_config('app.user_id', u_spvtim::text, true);
  select active_workers into n from app.readiness_summary(null, 'NONE');
  reset role;
  select count(distinct wk.id) into m from worker wk
   where wk.id in (select tm.worker_id from team_member tm where tm.team_id = team_t
                     and tm.valid_from <= today and (tm.valid_until is null or tm.valid_until >= today))
     and wk.deleted_at is null and wk.worker_status = 'ACTIVE';
  set local role app_authenticated;
  if n is distinct from m then raise exception 'A4 GAGAL: Supervisor Tim % (harus %)', n, m; end if;
  checks := checks + 2;

  -- A5 pekerja (SELF) dan tenant lain tidak mendapat agregat
  perform set_config('app.user_id', u_wrk::text, true);
  if exists (select 1 from app.readiness_summary(null, 'NONE')) then raise exception 'A5 GAGAL: pekerja mendapat agregat'; end if;
  perform set_config('app.user_id', u_b::text, true);
  if (select coalesce(sum(active_workers), 0) from app.readiness_summary(null, 'NONE')) <> (
       select count(*) from worker where organization_id = org_b and deleted_at is null and worker_status = 'ACTIVE') then
    raise exception 'A5 GAGAL: tenant lain tercampur';
  end if;
  checks := checks + 2;

  -- A6 jenis syarat belum terpenuhi: untuk pemegang scope; di luar scope kosong
  perform set_config('app.user_id', u_spvtim::text, true);
  ft := app.readiness_failing_types((select snapshot_id from readiness_current where worker_id = w_t));
  if ft is distinct from array['COMPETENCY'] then raise exception 'A6 GAGAL: jenis %', ft; end if;
  reset role;
  select snapshot_id into prof from readiness_current where worker_id = w_t;
  set local role app_authenticated;
  perform set_config('app.user_id', u_b::text, true);
  if app.readiness_failing_types(prof) <> '{}'::text[] then raise exception 'A6 GAGAL: tenant lain membaca jenis syarat'; end if;
  checks := checks + 2;

  -- A7 syarat berakhir <= 30 hari dihitung; group_by tidak dikenal ditolak
  reset role;
  insert into worker_competency (organization_id, site_id, worker_id, competency_id, valid_from, valid_until, created_by,
                                 verification_status, verified_by, verified_at)
  select org_a, site_id, w_t, cmp, today - 10, today + 10, u_mgr, 'VERIFIED', u_adm, now() from worker where id = w_t;
  perform app.readiness_evaluate(w_t, 'EVENT', null);
  set local role app_authenticated;
  perform set_config('app.user_id', u_mgr::text, true);
  if (select expiring_30 from app.readiness_summary(null, 'NONE')) < 1 then raise exception 'A7 GAGAL: syarat berakhir tidak dihitung'; end if;
  begin
    perform app.readiness_summary(null, 'WORKER');
    raise exception 'A7 GAGAL: group_by tidak dikenal diterima';
  exception when invalid_parameter_value then null;
  end;
  checks := checks + 2;

  raise exception 'HASIL_UJI LULUS: % pemeriksaan Dashboard WRR (perubahan uji dibatalkan)', checks;
end
$test$;
