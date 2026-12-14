// Isolated PostgreSQL/WASM checks. Never connects to a user's Supabase project.
// npm install --prefix .tools/sql-test --no-audit --no-fund @electric-sql/pglite@0.5.8
// node tool/test-supabase.mjs
// node tool/test-supabase.mjs --populated-upgrade
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
const { PGlite } = await import('../.tools/sql-test/node_modules/@electric-sql/pglite/dist/index.js');
const db = new PGlite();
const a = randomUUID(), b = randomUUID();
const populatedUpgrade = process.argv.includes('--populated-upgrade');
const legacyTables = ['categories','weekly_goals','entries','journal','reviews','sync_conflicts',
  'schedule_blocks','academic_events','todo_topics','todo_tasks','category_states'];
let checks = 0;
const check = (value, message) => { assert.ok(value, message); checks++; };
const rejects = async (callback, message) => { await assert.rejects(callback, message); checks++; };
try {
  await db.exec(`
    create role authenticated noinherit;
    create role anon noinherit;
    create schema auth;
    create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
    $$;
    grant usage on schema auth, public to authenticated, anon;
    grant execute on function auth.uid() to authenticated, anon;
  `);
  await db.query('insert into auth.users values ($1),($2)',[a,b]);
  for (const file of ['001_initial.sql','002_sync.sql','003_causal_sync.sql','004_schedule_and_events.sql','005_journal_answers_schedule_description.sql','006_todo_list.sql','007_progress_bar_archiving.sql','008_schedule_block_colours.sql','009_monthly_event_colours.sql','010_yellow_planning_colour.sql','011_today.sql']) {
    if (populatedUpgrade && file === '011_today.sql') continue;
    const legacyJournal=randomUUID(), legacyBlock=randomUUID();
    if(file.startsWith('005')) {
      await db.query("insert into public.journal(id,user_id,learned,question,next,experiment) values ($1,$2,'Existing','Why?','Next','{}')",[legacyJournal,a]);
      await db.query("insert into public.schedule_blocks(id,user_id,title,weekday,start_minute,end_minute) values ($1,$2,'Existing class',1,510,600)",[legacyBlock,a]);
    }
    let legacyBefore;
    if(file.startsWith('007')) {
      await db.query("insert into public.categories(id,user_id,name,measurement,unit,floor,target,increment,step,position,active) values ($1,$2,'Legacy disabled','continuous','h',0,100,100,25,0,false)",[legacyJournal,a]);
      await db.query("insert into public.weekly_goals(id,user_id,category_id,week_start,name,measurement,unit,floor,target,increment,step,position) values ($1,$2,$3,'2026-09-21','Legacy disabled','continuous','h',0,100,100,25,0)",[legacyBlock,a,legacyJournal]);
      await db.query("insert into public.entries(id,user_id,goal_id,amount) values ($1,$2,$3,150)",[randomUUID(),a,legacyBlock]);
      legacyBefore=(await db.query('select to_jsonb(c) r from public.categories c where id=$1',[legacyJournal])).rows[0].r;
    }
    if(file.startsWith('008')) {
      await db.query("insert into public.schedule_blocks(id,user_id,title,weekday,start_minute,end_minute,description,sync_version,sync_writer,sync_history) values ($1,$2,'Legacy colour',1,510,600,'Room 4',4,'phone','{\"phone\":4}')",[legacyBlock,a]);
      legacyBefore=(await db.query('select to_jsonb(t) r from public.schedule_blocks t where id=$1',[legacyBlock])).rows[0].r;
    }
    if(file.startsWith('009')) {
      await db.query("insert into public.schedule_blocks(id,user_id,title,weekday,start_minute,end_minute,description,colour) values ($1,$2,'Preserve red',1,510,600,'Room 4','red')",[legacyBlock,a]);
      await db.query("insert into public.academic_events(id,user_id,title,event_date,event_type,note) values ($1,$2,'Legacy exam','2026-11-05','exam','Keep note')",[legacyJournal,a]);
      legacyBefore={block:(await db.query('select to_jsonb(t) r from public.schedule_blocks t where id=$1',[legacyBlock])).rows[0].r,event:(await db.query('select to_jsonb(t) r from public.academic_events t where id=$1',[legacyJournal])).rows[0].r};
    }
    await db.exec(await readFile(new URL(`../supabase/migrations/${file}`,import.meta.url),'utf8'));
    if(file.startsWith('009')) {
      const block=(await db.query('select to_jsonb(t) r from public.schedule_blocks t where id=$1',[legacyBlock])).rows[0].r;
      const event=(await db.query('select to_jsonb(t) r from public.academic_events t where id=$1',[legacyJournal])).rows[0].r;
      check(event.colour==='blue','009 defaults existing events to Blue');
      delete event.colour;
      check(JSON.stringify(block)===JSON.stringify(legacyBefore.block),'009 preserves block colour and every existing field');
      check(JSON.stringify(event)===JSON.stringify(legacyBefore.event),'009 preserves event content and sync metadata');
      await db.query('delete from public.schedule_blocks where id=$1',[legacyBlock]);
      await db.query('delete from public.academic_events where id=$1',[legacyJournal]);
    }

    if(file.startsWith('008')) {
      const after=(await db.query('select to_jsonb(t) r from public.schedule_blocks t where id=$1',[legacyBlock])).rows[0].r;
      check(after.colour==='blue','008 defaults existing blocks to Blue');
      delete after.colour;
      check(JSON.stringify(after)===JSON.stringify(legacyBefore),'008 preserves every legacy field and sync stamp');
      await db.query('delete from public.schedule_blocks where id=$1',[legacyBlock]);
    }

    if(file.startsWith('007')) {
      const after=(await db.query('select to_jsonb(c) r from public.categories c where id=$1',[legacyJournal])).rows[0].r;
      check(JSON.stringify(after)===JSON.stringify(legacyBefore),'007 leaves preexisting category timestamps, flags and sync metadata unchanged');
      check((await db.query('select amount from public.entries where goal_id=$1',[legacyBlock])).rows[0].amount===150,'007 preserves an existing ledger entry');
      check((await db.query('select count(*)::int n from public.category_states')).rows[0].n===0,'007 does not invent legacy history or timezone boundaries');
      await db.query('delete from public.entries where goal_id=$1',[legacyBlock]);
      await db.query('delete from public.weekly_goals where id=$1',[legacyBlock]);
      await db.query('delete from public.categories where id=$1',[legacyJournal]);
    }
    if(file.startsWith('005')) {
      const j=(await db.query('select * from public.journal where id=$1',[legacyJournal])).rows[0];
      const b=(await db.query('select * from public.schedule_blocks where id=$1',[legacyBlock])).rows[0];
      check(j.id===legacyJournal && j.learned==='Existing' && j.question==='Why?','005 preserves journal UUID and content');
      check(j.answer===null && j.answered_at===null,'005 defaults existing answers to null');
      check(b.id===legacyBlock && b.start_minute===510 && b.description===null,'005 preserves existing blocks with null description');
      await db.query('delete from public.journal where id=$1',[legacyJournal]);
      await db.query('delete from public.schedule_blocks where id=$1',[legacyBlock]);
    }
  }
  await db.exec('set role authenticated');
  async function asUser(id) { await db.query("select set_config('request.jwt.claim.sub',$1,false)",[id]); }
  await asUser(a);
  async function merge(table,row) {
    return (await db.query('select public.trackstudy_merge($1,$2::jsonb) result',[table,JSON.stringify(row)])).rows[0].result;
  }
  const stamp = {created_at:'2026-09-21T10:00:00Z',updated_at:'2026-09-21T10:00:00Z',sync_version:1,sync_writer:'device-a'};
  const category = {...stamp,id:randomUUID(),user_id:b,name:'Research',measurement:'continuous',unit:'h',floor:600,target:800,
    increment:100,step:25,position:0,active:true,archived_at:null};
  const savedCategory = await merge('categories',category);
  check(savedCategory.user_id === a,'Server must supply authenticated ownership, never trust JSON user_id');
  const retry = await merge('categories',category);
  check(retry.revision === savedCategory.revision,'Idempotent retry must not increment revision');
  const goal = {...stamp,id:randomUUID(),category_id:category.id,week_start:'2026-09-21',name:'Research',measurement:'continuous',unit:'h',floor:600,
    target:800,increment:100,step:25,position:0};
  await merge('weekly_goals',goal);
  const concurrentGoal = await merge('weekly_goals',{...goal,id:randomUUID(),sync_version:2,sync_writer:'device-b'});
  check(concurrentGoal.id === goal.id,'Concurrent snapshot creation must reconcile to one canonical UUID');
  const entry = {...stamp,id:randomUUID(),goal_id:goal.id,amount:150,source:'manual',undone_at:null};
  await merge('entries',entry);
  await merge('entries',entry);
  check((await db.query('select count(*)::int n from public.entries')).rows[0].n === 1,'Ledger retries must not duplicate entries');
  await merge('entries',{...entry,sync_version:3,undone_at:'2026-09-21T11:00:00Z'});
  const staleEntry = await merge('entries',{...entry,sync_version:2});
  check(staleEntry.undone_at !== null,'Stale upload must not resurrect an undone entry');
  check((await db.query("select count(*)::int n from public.sync_conflicts where table_name='entries'")).rows[0].n === 0,'Single-device +1.5, undo and stale retries must never produce entry conflicts');
  await rejects(() => merge('entries',{...entry,sync_version:4,amount:250}),'Ledger amount must be immutable');
  await rejects(() => merge('weekly_goals',{...goal,sync_version:4,measurement:'discrete',unit:''}),'Used goal units must not be reinterpreted');
  const journal = {...stamp,id:randomUUID(),learned:'A',question:'B',next:'C',experiment:{Hypothesis:'Test'},deleted_at:null};
  await merge('journal',journal);
  await merge('journal',{...journal,sync_version:10,sync_writer:'z',next:'Winner'});
  check((await merge('journal',{...journal,sync_version:10,sync_writer:'a',next:'Loser'})).next === 'Winner','Equal-version conflicts use deterministic writer ordering');
  check((await db.query("select count(*)::int n from public.sync_conflicts where payload->>'next'='Loser'")).rows[0].n === 1,'Losing journal text must be retained');
  const review = {...stamp,id:randomUUID(),week_start:'2026-09-21',content:{wentWrong:'Late',change:'Earlier',upcoming:'Meeting',wins:['A','B','C'],done:[false,false,false],danger:'Late',countermeasure:'Close laptop'},deleted_at:null};
  await merge('reviews',review);
  check((await merge('reviews',{...review,id:randomUUID(),sync_version:2})).id === review.id,'Concurrent weekly reviews must reconcile');
  const archived = await merge('categories',{...category,sync_version:20,active:false,archived_at:'2026-09-22T00:00:00Z'});
  check(archived.active === false && archived.archived_at !== null,'Archive tombstone must survive merge');
  // Every table: server-normalized own update -> pull -> next writer's observed
  // update. Neither case is concurrent, even though revision/updated_at change.
  for (const table of ['categories','weekly_goals','entries','journal','reviews']) {
    const current = (await db.query(`select to_jsonb(t) r from public.${table} t limit 1`)).rows[0].r;
    const beforeCount = (await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n;
    const updated = {...current,sync_version:100,sync_writer:current.sync_writer};
    if (table==='categories' || table==='weekly_goals') updated.target=1200;
    if (table==='entries') updated.undone_at=null;
    if (table==='journal') updated.next='Sequential own edit';
    if (table==='reviews') updated.content={...updated.content,change:'Sequential own edit'};
    const saved = await merge(table,updated);
    check(saved.sync_version===100 && saved.revision>current.revision,`${table}: authoritative version/revision returned`);
    const repeated = await merge(table,updated);
    check(repeated.revision===saved.revision,`${table}: retry does not rewrite`);
    const fromNextDevice = {...saved,sync_version:101,sync_writer:'next-device'};
    if (table==='categories' || table==='weekly_goals') fromNextDevice.target=1400;
    if (table==='entries') fromNextDevice.undone_at='2026-09-23T00:00:00Z';
    if (table==='journal') fromNextDevice.next='Observed other device edit';
    if (table==='reviews') fromNextDevice.content={...fromNextDevice.content,change:'Observed other device edit'};
    const successor = await merge(table,fromNextDevice);
    await merge(table,updated); // delayed earlier request cannot restore old data
    const pulled = (await db.query(`select to_jsonb(t) r from public.${table} t where id=$1`,[saved.id])).rows[0].r;
    check(pulled.sync_version===successor.sync_version,`${table}: stale response cannot overwrite descendant`);
    check((await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n===beforeCount,`${table}: own/observed edits are not conflicts`);
  }
  // A real race between devices with the same acknowledged base must still be
  // preserved, and retrying that losing request must not create more copies.
  const base = (await db.query('select to_jsonb(t) r from public.journal t where id=$1',[journal.id])).rows[0].r;
  await merge('journal',{...base,sync_version:200,sync_writer:'writer-a',next:'Concurrent A'});
  const raceWinner = await merge('journal',{...base,sync_version:200,sync_writer:'writer-z',next:'Concurrent Z'});
  check(raceWinner.next==='Concurrent Z','Real divergent concurrent edit still resolves deterministically');
  const raceCopies = (await db.query("select count(*)::int n from public.sync_conflicts where payload->>'next'='Concurrent A'")).rows[0].n;
  check(raceCopies===1,'Real conflict retains the losing payload');
  await merge('journal',{...base,sync_version:200,sync_writer:'writer-a',next:'Concurrent A'});
  check((await db.query("select count(*)::int n from public.sync_conflicts where payload->>'next'='Concurrent A'")).rows[0].n===1,'Resolved history makes losing retries idempotent');
  const equalBase = raceWinner;
  await merge('journal',{...equalBase,sync_version:300,sync_writer:'equal-a',next:'Identical concurrent content'});
  const beforeEqual=(await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n;
  await merge('journal',{...equalBase,sync_version:300,sync_writer:'equal-z',next:'Identical concurrent content'});
  check((await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n===beforeEqual,'Identical user content is not a conflict');

  // Simulate an obsolete v002 same-installation copy; archival retains evidence.
  const currentEntry=(await db.query('select to_jsonb(t) r from public.entries t where id=$1',[entry.id])).rows[0].r;
  const copy={...currentEntry,sync_version:100,undone_at:null};
  await db.query("insert into public.sync_conflicts(user_id,table_name,record_id,version,writer,payload) values($1,'entries',$2,100,$3,$4)",[a,entry.id,currentEntry.sync_writer,JSON.stringify(copy)]);
  async function archiveCopy(row,version,writer) {
    return (await db.query('select public.trackstudy_archive_entry_copy($1,$2,$3) ok',[JSON.stringify(row),version,writer])).rows[0].ok;
  }
  check(await archiveCopy({...currentEntry,undone_at:null},100,currentEntry.sync_writer)===false,'Archive refuses local/remote disagreement');
  check(await archiveCopy(currentEntry,100,'wrong-device')===false,'Archive refuses another writer');
  check(await archiveCopy(currentEntry,100,currentEntry.sync_writer)===true,'Verified same-installation obsolete copy can be archived explicitly');
  check((await db.query("select archived_at,payload from public.sync_conflicts where table_name='entries' and writer=$1 and version=100",[currentEntry.sync_writer])).rows[0].archived_at!==null,'Archival keeps original payload and records an archive timestamp');
  check((await db.query('select to_jsonb(t) r from public.entries t where id=$1',[entry.id])).rows[0].r.sync_version===currentEntry.sync_version,'Archival never mutates the ledger');
  await rejects(() => db.exec("update public.sync_conflicts set payload='{}'::jsonb"),'Archive permission cannot rewrite conflict evidence');
  await rejects(() => merge('journal',{...journal,id:randomUUID(),sync_history:{bad:'not-a-counter'}}),'Malformed causal counters must be rejected');
  const planning = {
    schedule_blocks: {...stamp,id:randomUUID(),title:'Gym',weekday:1,start_minute:510,end_minute:600,deleted_at:null},
    academic_events: {...stamp,id:randomUUID(),title:'NLP Test',event_date:'2026-10-07',event_type:'test',note:'Prepare',deleted_at:null}
  };
  for (const [table,row] of Object.entries(planning)) {
    const saved = await merge(table,{...row,user_id:b});
    check(saved.user_id===a,`${table}: ownership supplied by authenticated user`);
    check((await merge(table,row)).revision===saved.revision,`${table}: own echo idempotent`);
    const next = await merge(table,{...saved,sync_version:5,sync_writer:'phone',title:'Phone edit'});
    check(next.title==='Phone edit',`${table}: observed edit from second device`);
    check((await db.query('select count(*)::int n from public.sync_conflicts where table_name=$1',[table])).rows[0].n===0,`${table}: no false conflicts`);
    await db.exec("set timezone='Pacific/Honolulu'");
    const pulled = (await db.query(`select to_jsonb(t) r from public.${table} t where id=$1`,[row.id])).rows[0].r;
    check(table==='academic_events'?pulled.event_date==='2026-10-07':pulled.start_minute===510,`${table}: calendar/wall time never shifts with timezone`);
    await db.exec("set timezone='UTC'");
    await merge(table,{...next,sync_version:6,sync_writer:'race-a',title:'Race A'});
    const winner=await merge(table,{...next,sync_version:6,sync_writer:'race-z',title:'Race Z'});
    check(winner.title==='Race Z',`${table}: real concurrent edit resolves deterministically`);
    check((await db.query('select count(*)::int n from public.sync_conflicts where table_name=$1',[table])).rows[0].n===1,`${table}: concurrent losing text retained`);
    await merge(table,{...next,sync_version:6,sync_writer:'race-a',title:'Race A'});
    check((await db.query('select count(*)::int n from public.sync_conflicts where table_name=$1',[table])).rows[0].n===1,`${table}: losing retry adds no duplicate conflicts`);
    const tombstone=await merge(table,{...winner,sync_version:7,deleted_at:'2026-09-27T00:00:00Z'});
    await merge(table,next);
    check((await db.query(`select deleted_at from public.${table} where id=$1`,[row.id])).rows[0].deleted_at!==null,`${table}: deletion cannot be resurrected by stale upload`);
    check((await merge(table,tombstone)).revision===tombstone.revision,`${table}: tombstone retry idempotent`);
    await rejects(()=>db.exec(`delete from public.${table}`),`${table}: physical deletion denied`);
    await rejects(()=>merge(table,{...row,id:randomUUID(),title:' '}),`${table}: empty title rejected`);
  }
  await rejects(()=>merge('schedule_blocks',{...planning.schedule_blocks,id:randomUUID(),end_minute:510}),'Invalid time interval rejected');
  for (const table of ['schedule_blocks','academic_events']) {
    let saved=await merge(table,{...planning[table],id:randomUUID()});
    check(saved.colour==='blue',`${table}: omitted new colour defaults to Blue`);
    for (const colour of ['blue','orange','green','red','black','yellow']) {
      saved=await merge(table,{...saved,colour,sync_version:saved.sync_version+1});
      check(saved.colour===colour,`${table}: persist ${colour}`);
    }
    const older={...saved,title:'Older client title',sync_version:saved.sync_version+1,sync_writer:'older-client'};
    delete older.colour;
    const oldSaved=await merge(table,older);
    check(oldSaved.colour==='yellow' && oldSaved.title==='Older client title',`${table}: omitted colour preserves Yellow on a winning edit`);
    check((await merge(table,older)).revision===oldSaved.revision,`${table}: old-client retry is idempotent`);
    for (const colour of [null,'purple',42,'Black']) {
      await rejects(()=>merge(table,{...oldSaved,colour,sync_version:40}),`${table}: reject invalid explicit colour ${colour}`);
      await rejects(()=>db.query(`update public.${table} set colour=$1 where id=$2`,[colour,oldSaved.id]),`${table}: direct colour constraint ${colour}`);
    }
    const prior=(await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n;
    await merge(table,{...oldSaved,colour:'orange',sync_version:50,sync_writer:'palette-a'});
    const winner=await merge(table,{...oldSaved,colour:'yellow',sync_version:50,sync_writer:'palette-z'});
    check(winner.colour==='yellow',`${table}: concurrent colour winner follows existing ordering`);
    check((await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n===prior+1,`${table}: retains losing colour in conflict history`);
    await merge(table,older);
    check((await db.query(`select colour from public.${table} where id=$1`,[oldSaved.id])).rows[0].colour==='yellow',`${table}: stale older client cannot reset colour`);
    await asUser(b);
    check((await db.query(`select id from public.${table} where id=$1`,[oldSaved.id])).rows.length===0,`${table}: palette migration retains RLS`);
    await rejects(()=>merge(table,{...winner,sync_version:60}),`${table}: another owner cannot edit colours`);
    await asUser(a);
  }

  const colourBase=await merge('schedule_blocks',{...planning.schedule_blocks,id:randomUUID()});
  check(colourBase.colour==='blue','Older client insert defaults to Blue');
  let colourSaved=colourBase;
  for (const colour of ['orange','green','red','blue']) {
    colourSaved=await merge('schedule_blocks',{...colourSaved,colour,sync_version:colourSaved.sync_version+1,sync_writer:'colour-phone'});
    check(colourSaved.colour===colour,`Persist ${colour} through merge`);
  }
  colourSaved=await merge('schedule_blocks',{...colourSaved,colour:'red',description:'Keep description',sync_version:20});
  const oldClient={...colourSaved,title:'Old client edit',sync_version:21,sync_writer:'old-phone'};
  delete oldClient.colour;
  delete oldClient.description;
  const oldSaved=await merge('schedule_blocks',oldClient);
  check(oldSaved.colour==='red' && oldSaved.description==='Keep description','Older client preserves both colour and description');
  check(oldSaved.title==='Old client edit','Older client edits still save');
  check((await merge('schedule_blocks',oldClient)).revision===oldSaved.revision,'Older client retry is idempotent');
  const beforeColourRace=(await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n;
  await merge('schedule_blocks',{...oldSaved,colour:'orange',sync_version:30,sync_writer:'colour-a'});
  const colourWinner=await merge('schedule_blocks',{...oldSaved,colour:'green',sync_version:30,sync_writer:'colour-z'});
  check(colourWinner.colour==='green','Concurrent colour edits keep deterministic causal merge');
  check((await db.query('select count(*)::int n from public.sync_conflicts')).rows[0].n===beforeColourRace+1,'Concurrent losing colour retained');
  await merge('schedule_blocks',oldClient);
  check((await db.query('select colour from public.schedule_blocks where id=$1',[colourBase.id])).rows[0].colour==='green','Stale older client cannot erase newer colour');
  for (const colour of [null,'purple','Blue',42]) {
    await rejects(()=>merge('schedule_blocks',{...colourWinner,colour,sync_version:40}),`Reject unsupported colour ${colour}`);
    await rejects(()=>merge('schedule_blocks',{...planning.schedule_blocks,id:randomUUID(),colour}),`Reject invalid new colour ${colour}`);
  }
  await rejects(()=>db.query("update public.schedule_blocks set colour='purple' where id=$1",[colourBase.id]),'Direct writes obey colour constraint');
  await asUser(b);
  check((await db.query('select id from public.schedule_blocks where id=$1',[colourBase.id])).rows.length===0,'Colour migration preserves owner read isolation');
  await rejects(()=>merge('schedule_blocks',{...colourWinner,colour:'red',sync_version:50}),'Colour migration preserves ownership on write');
  await asUser(a);

  await rejects(()=>merge('schedule_blocks',{...planning.schedule_blocks,id:randomUUID(),weekday:8}),'Invalid weekday rejected');
  await rejects(()=>merge('academic_events',{...planning.academic_events,id:randomUUID(),event_date:'2026-02-30'}),'Invalid date rejected');
  await rejects(()=>merge('academic_events',{...planning.academic_events,id:randomUUID(),event_type:'unknown'}),'Invalid event type rejected');
  const unanswered=await merge('journal',{...journal,id:randomUUID()});
  const answered=await merge('journal',{...unanswered,sync_version:2,sync_writer:'phone',answer:'Objective explanation',answered_at:'2026-09-29T10:00:00Z'});
  check(answered.answer==='Objective explanation' && answered.question===unanswered.question,'Answer is stored without replacing question');
  check((await merge('journal',answered)).revision===answered.revision,'Answer echo does not create a new revision');
  const legacyAnswer={...answered,sync_version:3,sync_writer:'older-client',learned:'Legacy edit'};delete legacyAnswer.answer;delete legacyAnswer.answered_at;
  const preserved=await merge('journal',legacyAnswer);
  check(preserved.answer===answered.answer && preserved.answered_at===answered.answered_at,'Older client omissions cannot erase an answer');
  const cleared=await merge('journal',{...preserved,sync_version:4,answer:null,answered_at:null});
  check(cleared.answer===null && cleared.answered_at===null && cleared.question===unanswered.question,'Explicit answer clear retains question');
  await rejects(()=>merge('journal',{...cleared,sync_version:5,question:' ',answer:'Meaningless'}),'Answer with empty question is rejected');
  const answerA=await merge('journal',{...cleared,sync_version:10,sync_writer:'answer-a',answer:'Answer A',answered_at:'2026-09-29T11:00:00Z'});
  const answerZ=await merge('journal',{...cleared,sync_version:10,sync_writer:'answer-z',answer:'Answer Z',answered_at:'2026-09-29T11:00:00Z'});
  check(answerZ.answer==='Answer Z','Concurrent answers converge using existing causal ordering');
  check((await db.query("select count(*)::int n from public.sync_conflicts where record_id=$1 and payload->>'answer'='Answer A'",[answerA.id])).rows[0].n===1,'Concurrent losing answer is retained as evidence');
  await merge('journal',answerZ);
  check((await db.query("select count(*)::int n from public.sync_conflicts where record_id=$1",[answerA.id])).rows[0].n===1,'Answer echo does not duplicate conflict evidence');
  const described=await merge('schedule_blocks',{...planning.schedule_blocks,id:randomUUID(),description:'V0.04'});
  check(described.description==='V0.04','Description stored on existing block model');
  const editedDescription=await merge('schedule_blocks',{...described,sync_version:2,description:'V0.05'});
  check(editedDescription.description==='V0.05','Description edit is synchronized');
  const legacyDescription={...editedDescription,sync_version:3,title:'Older client title'};delete legacyDescription.description;
  const preservedDescription=await merge('schedule_blocks',legacyDescription);
  check(preservedDescription.description==='V0.05','Older client omissions cannot erase description');
  const clearedDescription=await merge('schedule_blocks',{...preservedDescription,sync_version:4,description:null});
  check(clearedDescription.description===null,'Description clears explicitly');
  check((await merge('schedule_blocks',clearedDescription)).revision===clearedDescription.revision,'Description clearing is idempotent');
  await rejects(()=>merge('schedule_blocks',{...described,id:randomUUID(),description:'x'.repeat(2001)}),'Overlong description rejected');
  // Public-readiness audit: exercise every private table, not just categories.
  const topic = await merge('todo_topics',{...stamp,id:randomUUID(),title:'Investigação',position:0,deleted_at:null,user_id:b});
  check(topic.user_id===a,'Topic ownership is assigned by the authenticated session');
  const task = await merge('todo_tasks',{...stamp,id:randomUUID(),topic_id:topic.id,text:'Ler Capítulo 5',position:0,completed_at:null,deleted_at:null});
  check((await merge('todo_tasks',task)).revision===task.revision,'Task retry is idempotent');
  const ordered = await merge('todo_tasks',{...task,sync_version:2,sync_writer:'phone',position:3,text:'Edited task'});
  check(ordered.position===3 && ordered.text==='Edited task','Task order and edits synchronize');
  const completed = await merge('todo_tasks',{...ordered,sync_version:3,completed_at:'2026-10-26T11:00:00Z'});
  check(completed.completed_at!==null,'Completion timestamp persists');
  const restored = await merge('todo_tasks',{...completed,sync_version:4,completed_at:null,position:4});
  check(restored.completed_at===null && restored.position===4,'Restoration preserves identity and updates position');
  const deleted = await merge('todo_tasks',{...restored,sync_version:5,deleted_at:'2026-10-26T12:00:00Z'});
  const lateEdit = await merge('todo_tasks',{...task,sync_version:10000,sync_writer:'offline-device',text:'Stale offline edit'});
  check(lateEdit.deleted_at!==null,'Permanent task deletion wins against higher concurrent counters');
  check((await merge('todo_tasks',deleted)).deleted_at!==null,'Deleted task retry remains deleted');
  await rejects(()=>db.query('update public.todo_tasks set deleted_at=null where id=$1',[task.id]),'Direct update cannot clear a task tombstone');
  const secondTopic = await merge('todo_topics',{...topic,id:randomUUID(),title:'Second topic'});
  await rejects(()=>merge('todo_tasks',{...task,sync_version:10001,topic_id:secondTopic.id,deleted_at:'2026-10-26T12:00:00Z'}),'A task cannot move to another topic');
  const deletedTopic = await merge('todo_topics',{...topic,sync_version:2,deleted_at:'2026-10-26T12:00:00Z'});
  check((await merge('todo_topics',{...topic,sync_version:20000,sync_writer:'offline-device',title:'Old topic edit'})).deleted_at!==null,'Deleted topic cannot be resurrected');
  const lateChild = await merge('todo_tasks',{...task,id:randomUUID(),text:'Created offline after parent deletion'});
  check(lateChild.deleted_at===deletedTopic.deleted_at,'Late child creation inherits parent tombstone');
  await rejects(()=>merge('todo_topics',{...topic,id:randomUUID(),title:' '}),'Empty topic title rejected');
  await rejects(()=>merge('todo_tasks',{...task,id:randomUUID(),text:' '}),'Empty task text rejected');
  await rejects(()=>merge('todo_tasks',{...task,id:randomUUID(),position:-1}),'Invalid ordering value rejected');
  await rejects(()=>merge('todo_tasks',{...task,id:randomUUID(),topic_id:randomUUID()}),'Missing topic rejected');
  await asUser(b);
  await rejects(()=>merge('todo_tasks',{...task,id:randomUUID()}),'Cross-owner parent reference rejected');
  await asUser(a);
  for (const table of ['todo_topics','todo_tasks']) {
    await rejects(()=>db.exec(`delete from public.${table}`),`${table}: physical deletion denied`);
  }
  const lifecycleId = randomUUID();
  const lifecycle = await merge('category_states',{
    ...stamp,id:lifecycleId,category_id:category.id,week_start:'2026-09-21',
    included:true,is_baseline:true,changed_at:stamp.created_at
  });
  check(lifecycle.id===lifecycleId,'Lifecycle identity is independent of an existing weekly goal');
  const duplicateLifecycle=await merge('category_states',{...lifecycle,id:randomUUID()});
  check(duplicateLifecycle.id===lifecycle.id,'Concurrent lifecycle creation reconciles its own natural key');
  const beforeArchive=(await db.query('select to_jsonb(e) r from public.entries e')).rows.map(r=>r.r);
  const exclude=await merge('category_states',{
    ...lifecycle,id:randomUUID(),week_start:'2026-09-28',included:false,is_baseline:false,
    changed_at:'2026-09-30T12:00:00Z',sync_version:301,sync_writer:'archive-device'
  });
  check((await db.query('select active from public.categories where id=$1',[category.id])).rows[0].active===false,'Lifecycle archive updates the global category cache');
  const lifecycleRestored=await merge('category_states',{
    ...lifecycle,id:randomUUID(),week_start:'2026-10-12',included:true,is_baseline:false,
    changed_at:'2026-10-15T12:00:00Z',sync_version:302,sync_writer:'restore-device'
  });
  await merge('weekly_goals',{...goal,id:randomUUID(),week_start:lifecycleRestored.week_start});
  check((await merge('category_states',lifecycleRestored)).id===lifecycleRestored.id,'A goal arriving later cannot replace an existing lifecycle identity');
  async function included(week) {
    return (await db.query(`select coalesce((select included from public.category_states
      where category_id=$1 and week_start<=$2::date order by is_baseline asc,
      case when not is_baseline then week_start end desc,week_start asc,id limit 1),true) included`,[category.id,week])).rows[0].included;
  }
  for(const [week,value] of [['2026-09-21',true],['2026-09-28',false],['2026-10-05',false],['2026-10-12',true]]) {
    check(await included(week)===value,`Four-week lifecycle: ${week} inclusion is ${value}`);
  }
  await merge('weekly_goals',{...goal,id:randomUUID(),week_start:'2026-10-05',sync_version:9999,sync_writer:'offline'});
  check(await included('2026-10-05')===false,'Late offline goal cannot reintroduce an excluded historical bar');
  await merge('category_states',{...lifecycle,id:randomUUID(),week_start:'2026-10-05',sync_version:10000,sync_writer:'late-upgrade'});
  check(await included('2026-10-05')===false,'A later upgrade baseline cannot reactivate an archived period');
  const sameWeekRestore=await merge('category_states',{...exclude,included:true,sync_version:10001,sync_writer:'restore-device'});
  check(await included('2026-09-28')===true,'Same-week restore includes previously recorded progress');
  const sameWeekArchive=await merge('category_states',{...sameWeekRestore,included:false,sync_version:10002});
  check(await included('2026-09-28')===false,'Same-week final archive excludes the entire week');
  await merge('category_states',{...lifecycle,id:sameWeekArchive.id,week_start:'2026-09-28',sync_version:20000});
  check(await included('2026-09-28')===false,'Even a high-version upgrade baseline cannot override an explicit decision');
  check((await db.query('select active from public.categories where id=$1',[category.id])).rows[0].active===true,'An earlier-week archive cannot overwrite a later-week global restore');
  await merge('categories',{...savedCategory,sync_version:30000,active:false,archived_at:'2026-10-16T00:00:00Z'});
  check((await db.query('select active from public.categories where id=$1',[category.id])).rows[0].active===true,'Stale global flags cannot diverge from authoritative lifecycle');
  for(const reverse of [false,true]) {
    const base={...lifecycleRestored,id:randomUUID(),week_start:reverse?'2026-11-02':'2026-10-26'};
    const archiveRace={...base,included:false,sync_version:40000,sync_writer:'race-a',is_baseline:false};
    const restoreRace={...base,included:true,sync_version:40000,sync_writer:'race-z',is_baseline:false};
    for(const row of reverse?[restoreRace,archiveRace]:[archiveRace,restoreRace]) await merge('category_states',row);
    check(await included(base.week_start)===true,`Concurrent archive/restore converges in upload order ${reverse}`);
  }
  check(JSON.stringify((await db.query('select to_jsonb(e) r from public.entries e')).rows.map(r=>r.r))===JSON.stringify(beforeArchive),'All archive/restore operations preserve ledger rows and undo timestamps exactly');
  await rejects(()=>db.exec('delete from public.category_states'),'Lifecycle physical deletion denied');
  await rejects(()=>merge('category_states',{...lifecycleRestored,id:randomUUID(),week_start:'2026-10-13'}),'Lifecycle rejects a non-Monday date');
  await rejects(()=>db.query('update public.category_states set week_start=$1 where id=$2',['2026-12-07',lifecycleRestored.id]),'Existing lifecycle identity cannot move to another week');
  const sourceTopic = await merge('todo_topics',{...stamp,id:randomUUID(),title:'Today source',position:0,deleted_at:null});
  const sourceTask = await merge('todo_tasks',{...stamp,id:randomUUID(),topic_id:sourceTopic.id,
    text:'Original',position:0,completed_at:null,deleted_at:null});
  if (populatedUpgrade) {
    await db.exec('reset role');
    const records = async table => (await db.query(
      `select to_jsonb(t) r from public.${table} t order by to_jsonb(t)::text`,
    )).rows;
    const snapshot = new Map();
    for (const table of legacyTables) {
      snapshot.set(table, await records(table));
      check(snapshot.get(table).length>0,`010 fixture has existing ${table}`);
    }
    const policies = async () => (await db.query(
      'select * from pg_policies where schemaname=$1 and tablename=any($2::text[]) order by tablename,policyname',
      ['public',legacyTables],
    )).rows;
    const grants = async () => (await db.query(
      "select relname,relrowsecurity,relforcerowsecurity,relacl::text from pg_class where relnamespace='public'::regnamespace and relname=any($1::text[]) order by relname",
      [legacyTables],
    )).rows;
    const mergePolicy = async () => (await db.query(
      "select prosecdef,proacl::text,proconfig from pg_proc where oid='public.trackstudy_merge(text,jsonb)'::regprocedure",
    )).rows;
    const before = [await policies(),await grants(),await mergePolicy()];
    await db.exec(await readFile(new URL('../supabase/migrations/011_today.sql',import.meta.url),'utf8'));
    for (const table of legacyTables) {
      assert.deepEqual(await records(table),snapshot.get(table),`011 changed existing ${table}`);
      checks++;
    }
    assert.deepEqual([await policies(),await grants(),await mergePolicy()],before,'011 changed existing access policies or grants');
    checks++;
    check((await records('today_items')).length===0,'011 adds no dated items to existing accounts');
    await db.exec('set role authenticated');
    await asUser(a);
  }
  const today = {...stamp,id:randomUUID(),plan_date:'2026-12-10',todo_task_id:sourceTask.id,text:null,
    position:0,colour:'black',start_minute:null,end_minute:null,completed_at:null,removed_at:null};
  const canonicalToday = await merge('today_items',today);
  const otherToday = await merge('today_items',{...today,id:randomUUID(),sync_writer:'device-b'});
  check(otherToday.id===canonicalToday.id,'Offline additions converge to one Today identity');
  check((await db.query('select count(*)::int n from public.today_items')).rows[0].n===1,'Only one linked membership exists');
  const removedToday = await merge('today_items',{...otherToday,sync_version:2,removed_at:stamp.created_at});
  const staleToday = await merge('today_items',{...otherToday,sync_writer:'device-a',sync_version:9,start_minute:541,end_minute:621});
  check(staleToday.removed_at===removedToday.removed_at,'Removal wins over a higher concurrent version');
  const readdedToday = await merge('today_items',{...removedToday,sync_writer:'device-c',sync_version:10,removed_at:null,position:1});
  check(readdedToday.removed_at===null && readdedToday.start_minute===null,'A re-add that saw the removal survives the unseen stale edit');
  const retryRemoval = await merge('today_items',staleToday);
  check(retryRemoval.removed_at===null,'Retrying the observed removal cannot undo the re-add');
  const timedToday = await merge('today_items',{...readdedToday,sync_version:11,start_minute:1415,end_minute:1440,colour:'yellow'});
  const clearedToday = await merge('today_items',{...timedToday,sync_version:12,start_minute:null,end_minute:null});
  check(clearedToday.end_minute===null && clearedToday.colour==='yellow','Explicit null clears the interval and preserves colour');
  const omittedTime = {...clearedToday,sync_version:13};
  delete omittedTime.start_minute;
  await rejects(()=>merge('today_items',omittedTime),'An omitted time field cannot clear an interval');
  for (const bad of [
    {plan_date:'2026-02-31'}, {start_minute:25}, {start_minute:1440,end_minute:1441},
    {start_minute:45.5,end_minute:60}, {colour:'purple'}, {text:'Independent name'},
    {completed_at:stamp.created_at},
  ]) {
    await rejects(()=>merge('today_items',{...clearedToday,...bad,sync_version:13}),'Malformed Today payload rejected');
  }
  const standaloneToday = await merge('today_items',{...today,id:randomUUID(),todo_task_id:null,text:'Today only'});
  const deletedStandalone = await merge('today_items',{...standaloneToday,sync_version:2,removed_at:stamp.created_at});
  const keptDeleted = await merge('today_items',{...deletedStandalone,sync_version:3,removed_at:null});
  check(keptDeleted.removed_at!==null,'Standalone removal is permanent for the UUID');
  await merge('todo_tasks',{...sourceTask,sync_version:2,deleted_at:stamp.created_at});
  check((await db.query('select todo_task_id from public.today_items where id=$1',[canonicalToday.id])).rows[0].todo_task_id===sourceTask.id,'Older To-Do deletion preserves the issued reference');
  const privateTables=[...legacyTables,'today_items'];
  const privateRows={};
  for(const table of privateTables) {
    privateRows[table]=(await db.query(`select to_jsonb(t) r from public.${table} t limit 1`)).rows[0].r;
    check((await db.query('select relrowsecurity from pg_class where oid=$1::regclass',[`public.${table}`])).rows[0].relrowsecurity,`${table}: RLS enabled`);
    await rejects(()=>db.query(`update public.${table} set user_id=$1 where user_id=$2`,[b,a]),`${table}: current owner cannot transfer ownership`);
  }
  const functions=(await db.query("select proname,prosecdef,proconfig from pg_proc join pg_namespace n on n.oid=pronamespace where n.nspname='public' and proname like 'trackstudy_%'")).rows;
  check(functions.every(f=>!f.prosecdef),'All TrackStudy functions execute with invoker permissions');
  check(functions.every(f=>f.proconfig?.includes('search_path=""')),'All TrackStudy functions use an empty search path');
  await asUser(b);
  check(await archiveCopy(currentEntry,100,currentEntry.sync_writer)===false,'Another account cannot archive this entry copy');
  for (const table of privateTables) {
    check((await db.query(`select count(*)::int n from public.${table}`)).rows[0].n === 0,`RLS hides another account's ${table}`);
  }
  for(const [table,row] of Object.entries(planning)) {
    await rejects(()=>merge(table,{...row,sync_version:1000}),`${table}: another user cannot take ownership`);
    check((await db.query(`update public.${table} set title='Intrusion' where id=$1 returning id`,[row.id])).rows.length===0,`${table}: cross-user update hidden`);
  }
  check((await db.query('update public.categories set name=$1 where id=$2 returning id',['Intrusion',category.id])).rows.length === 0,'Cross-user updates are hidden by RLS');
  await rejects(() => merge('entries',{...entry,id:randomUUID()}),'Composite FK/entry validation must reject cross-user goal references');
  await rejects(() => merge('weekly_goals',{...goal,id:randomUUID(),week_start:'2026-10-12'}),'Composite FK rejects cross-user category references');
  await rejects(() => merge('category_states',{...lifecycle,id:randomUUID(),week_start:'2026-12-07'}),'Lifecycle composite FK rejects cross-user category references');
  await rejects(() => merge('today_items',{...today,id:randomUUID()}),'Today merge rejects cross-account sources');
  await rejects(() => db.query(
    'insert into public.today_items(id,user_id,plan_date,todo_task_id,position) values($1,$2,$3,$4,0)',
    [randomUUID(),b,today.plan_date,sourceTask.id],
  ),'Today composite foreign key rejects direct cross-account sources');
  for (const table of privateTables) {
    const forged={...privateRows[table],id:randomUUID(),record_id:randomUUID(),user_id:a};
    await rejects(()=>db.query(`insert into public.${table} select * from jsonb_populate_record(null::public.${table},$1::jsonb)`,[JSON.stringify(forged)]),`${table}: direct insert cannot impersonate another owner`);
    if(table!=='sync_conflicts') {
      check((await db.query(`update public.${table} set updated_at=now() where user_id=$1 returning id`,[a])).rows.length===0,`${table}: direct cross-user updates see no rows`);
      await rejects(()=>merge(table,{...privateRows[table],sync_version:99999,sync_writer:'intruder'}),`${table}: merge cannot claim another owner's UUID`);
    } else {
      check((await db.query('update public.sync_conflicts set archived_at=now() where user_id=$1 returning record_id',[a])).rows.length===0,'Conflict archival cannot touch another account');
    }
  }
  await rejects(() => merge('categories',{...category,sync_version:100}),'Cannot take ownership of another user UUID');
  await asUser(a);
  check((await db.query('select name from public.categories where id=$1',[category.id])).rows[0].name === 'Research','Cross-user attempts leave data unchanged');
  await rejects(() => db.exec('delete from public.entries'),'Physical deletion must not be granted');
  await rejects(() => merge('preferences',{}),'RPC table whitelist must reject arbitrary tables');
  await db.exec('reset role; set role anon');
  await rejects(() => db.exec('select * from public.categories'),'Anonymous table reads must be denied');
  await rejects(() => merge('categories',category),'Anonymous merge must be denied');
  await rejects(() => archiveCopy(currentEntry,100,currentEntry.sync_writer),'Anonymous archive must be denied');
  for(const table of Object.keys(planning)) await rejects(()=>db.exec(`select * from public.${table}`),`${table}: anonymous reads denied`);
  for(const table of privateTables) {
    await rejects(()=>db.exec(`select * from public.${table}`),`${table}: anonymous read denied`);
    await rejects(()=>db.query(`insert into public.${table} select * from jsonb_populate_record(null::public.${table},$1::jsonb)`,[JSON.stringify(privateRows[table])]),`${table}: anonymous insert denied`);
    await rejects(()=>db.query(`update public.${table} set user_id=$1`,[b]),`${table}: anonymous update denied`);
    await rejects(()=>db.exec(`delete from public.${table}`),`${table}: anonymous delete denied`);
  }
  await db.exec('reset role; set role authenticated');
  await asUser(a);
  const legacySource = await merge('todo_tasks',{
    ...sourceTask,id:randomUUID(),text:'Legacy completion',
    completed_at:'2026-12-10T09:00:00Z',deleted_at:null,
  });
  const legacyToday = await merge('today_items',{
    ...today,id:randomUUID(),todo_task_id:legacySource.id,
  });
  await db.exec('reset role');
  await db.exec(await readFile(new URL('../supabase/migrations/012_today_carryover.sql',import.meta.url),'utf8'));
  await db.exec('set role authenticated');
  await asUser(a);
  const migrated = (await db.query('select * from public.today_items where id=$1',[legacyToday.id])).rows[0];
  check(migrated.legacy_completed_at!==null && migrated.completed_at===null,'012 keeps the previously visible linked completion');
  check(migrated.sync_version===legacyToday.sync_version && migrated.revision===legacyToday.revision &&
    JSON.stringify(migrated.sync_history)===JSON.stringify(legacyToday.sync_history) &&
    migrated.updated_at.toISOString()===new Date(legacyToday.updated_at).toISOString(),
    '012 keeps the existing sync clock, history, revision and timestamp');
  await rejects(()=>merge('today_items',{...legacyToday,sync_version:20}),'1.12 Today writes are rejected');
  await rejects(()=>merge('todo_tasks',{...legacySource,sync_version:20}),'1.12 To-Do writes are rejected');
  check((await merge('categories',category)).id===category.id,'Unrelated sync still uses the existing merge');

  async function merge13(table,row) {
    return (await db.query('select public.trackstudy_merge_v13($1,$2::jsonb) result',[table,JSON.stringify(row)])).rows[0].result;
  }
  const fields = {lineage:null,decision:null,manual:true,carry_enabled:true,legacy_completed_at:null,field_versions:{}};
  for (const reverse of [false,true]) {
    const root = await merge13('today_items',{...today,...fields,id:randomUUID(),todo_task_id:null,text:'Standalone'});
    const carry = await merge13('today_items',{
      ...root,id:randomUUID(),lineage:root.id,plan_date:'2026-12-11',
      manual:false,start_minute:null,end_minute:null,
    });
    const completed = {
      ...carry,manual:true,decision:[10,'win','2026-12-11','2026-12-11T09:00:00Z',true],
      sync_version:10,sync_writer:'win',
    };
    const edited = {
      ...carry,manual:true,start_minute:610,end_minute:660,position:9,colour:'red',text:'Renamed',
      field_versions:{interval:[11,'phone'],position:[11,'phone'],colour:[11,'phone'],text:[11,'phone']},
      sync_version:11,sync_writer:'phone',
    };
    const updates = reverse ? [edited,completed] : [completed,edited];
    await merge13('today_items',updates[0]);
    const merged = await merge13('today_items',updates[1]);
    check(merged.decision[4]===true && merged.position===9 &&
      merged.start_minute===610 && merged.colour==='red' && merged.text==='Renamed',
      'Independent completion, position, interval, colour and text survive either upload order');
    const repeated = await merge13('today_items',updates[0]);
    check(repeated.revision===merged.revision && repeated.id===carry.id,'A stale retry leaves the reconciled revision unchanged');
    check((await merge13('today_items',{...carry,sync_version:2,manual:false})).manual,
      'Automatic generation cannot replace a manual edit');
    const reopened = await merge13('today_items',{
      ...merged,decision:[12,'phone','2026-12-11','2026-12-11T10:00:00Z',false],
      sync_version:12,sync_writer:'phone',
    });
    check(reopened.decision[4]===false && reopened.start_minute===610,'Causal reopening preserves independent interval');
    await asUser(b);
    await rejects(()=>merge13('today_items',{...carry,id:randomUUID()}),'Cannot link a carried occurrence to another owner');
    await asUser(a);
  }

  const baseTodo = {...legacySource,today_decisions:{},sync_version:20,sync_writer:'win'};
  await merge13('todo_tasks',baseTodo);
  const aDecision = [21,'win','2026-12-12','2026-12-12T10:00:00Z',true];
  const bDecision = [22,'phone','2026-12-12','2026-12-12T12:00:00Z',false];
  await merge13('todo_tasks',{...baseTodo,today_decisions:{'2026-12-10':aDecision},sync_version:21});
  const joinedTodo = await merge13('todo_tasks',{
    ...baseTodo,today_decisions:{'2026-12-12':bDecision},sync_version:22,sync_writer:'phone',
  });
  check(joinedTodo.completed_at===null && Object.keys(joinedTodo.today_decisions).length===2,
    'To-Do log combines dated decisions and a later explicit reopening controls the source');
  await rejects(()=>merge13('todo_tasks',{...baseTodo, today_decisions:{'2026-02-31':aDecision}}),
    'Invalid dates are rejected by the new RPC');

  const active = await merge13('today_items',{
    ...today,...fields,id:randomUUID(),plan_date:'2026-12-13',todo_task_id:legacySource.id,
    sync_version:30,sync_writer:'planner',field_versions:{membership:[30,'planner']},
  });
  const removed = await merge13('today_items',{
    ...active,removed_at:'2026-12-13T10:00:00Z',sync_version:31,sync_writer:'remover',
    field_versions:{...active.field_versions,membership:[31,'remover']},
  });
  const stale = {
    ...active, start_minute:610,end_minute:660,colour:'red',sync_version:40,sync_writer:'editor',
    field_versions:{...active.field_versions,interval:[40,'editor'],colour:[40,'editor']},
  };
  check((await merge13('today_items',stale)).removed_at!==null,
    'Removing a membership wins over an unseen interval edit');
  const readded = await merge13('today_items',{
    ...removed,removed_at:null,start_minute:null,end_minute:null,colour:'black',
    sync_version:35,sync_writer:'planner',field_versions:{
      membership:[35,'planner',removed.sync_history],interval:[35,'planner'],colour:[35,'planner'],
    },
  });
  check(readded.removed_at===null && readded.start_minute===null && readded.colour==='black',
    'A re-add that saw removal resets the interval even after a higher stale edit');
  check((await merge13('today_items',stale)).revision===readded.revision,
    'A delayed stale edit cannot return after re-add');

  console.log(`PASS: all migrations executed; ${checks} PostgreSQL merge, idempotency, ownership, RLS, tombstone and conflict checks passed.`);
} finally { await db.close(); }
