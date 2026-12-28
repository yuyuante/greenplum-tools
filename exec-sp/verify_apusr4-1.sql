do
$$
begin
perform db_owner.proc_exec_sp($q$db_owner.proc_gen_hpoiacct2('20260915','XXX')$q$);
end
$$;
select * from db_owner.hpoiacct2 where hpoiacct_yymmdd = '20260915';


do
$$
begin
perform db_owner.proc_exec_sp($q$db_owner.proc_gen_inv_2side('20260915','20260915','','','','Y',0,0,'0','XXX')$q$);
end
$$;
select * from tmp_acc_code_list;
select * from tmp_id_list;
select * from tmp_kind_id_list;
select * from tmp_2side;
select * from tmp_jn_2side_insider;
select * from tmp_insider;
select * from tmp_report1;
select * from tmp_m_fab;
select * from tmp_m_oab;
select * from tmp_m_oab_ah;
select * from tmp_report;
select * from tmp_remark1;
select * from tmp_remark2;
select * from t1;