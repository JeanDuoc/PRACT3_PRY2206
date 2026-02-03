SET SERVEROUTPUT ON;

---------------------------------------------------------------
-- PARAMETRO (BIND)
---------------------------------------------------------------
VARIABLE b_anio_proceso NUMBER;
BEGIN
  :b_anio_proceso := 2025;   -- <-- cambia aquí el año si lo necesitas
END;
/
---------------------------------------------------------------
-- CASO 1: Generar PAGO_MOROSO (pagos fuera de plazo)
---------------------------------------------------------------
DECLARE
  /* Año a procesar por BIND */
  v_anio_proceso NUMBER := :b_anio_proceso;

  /* Multas por día (Tabla 1) */
  TYPE t_multas IS VARRAY(7) OF NUMBER;
  v_multas t_multas := t_multas(1200,1300,1700,1900,1100,2000,2300);

  /* Registro para insertar (usando %TYPE) */
  TYPE r_moroso IS RECORD (
    pac_run        PAGO_MOROSO.PAC_RUN%TYPE,
    pac_dv_run     PAGO_MOROSO.PAC_DV_RUN%TYPE,
    pac_nombre     PAGO_MOROSO.PAC_NOMBRE%TYPE,
    ate_id         PAGO_MOROSO.ATE_ID%TYPE,
    fecha_venc     PAGO_MOROSO.FECHA_VENC_PAGO%TYPE,
    fecha_pago     PAGO_MOROSO.FECHA_PAGO%TYPE,
    dias_mora      PAGO_MOROSO.DIAS_MOROSIDAD%TYPE,
    especialidad   PAGO_MOROSO.ESPECIALIDAD_ATENCION%TYPE,
    monto_multa    PAGO_MOROSO.MONTO_MULTA%TYPE
  );
  v_row r_moroso;

  /* Variables auxiliares */
  v_tarifa_dia NUMBER := 0;
  v_anno_nac   NUMBER := 0;
  v_desc_porc  NUMBER := 0;
  v_insertados NUMBER := 0;

  /* Cursor explícito: pagos atrasados del año */
  CURSOR c_morosos IS
    SELECT
      p.pac_run,
      p.dv_run,
      (p.pnombre || ' ' || NVL(p.snombre,'') || ' ' || p.apaterno || ' ' || p.amaterno) AS pac_nombre,
      a.ate_id,
      pa.fecha_venc_pago,
      pa.fecha_pago,
      p.fecha_nacimiento AS fecha_nac,
      e.nombre AS especialidad
    FROM atencion a
    JOIN paciente p
      ON p.pac_run = a.pac_run
    JOIN pago_atencion pa
      ON pa.ate_id = a.ate_id
    JOIN especialidad e
      ON e.esp_id = a.esp_id
    WHERE pa.fecha_pago IS NOT NULL
      AND pa.fecha_pago > pa.fecha_venc_pago
      AND EXTRACT(YEAR FROM pa.fecha_pago) = v_anio_proceso
    ORDER BY pa.fecha_venc_pago ASC, p.apaterno ASC;

  /* Función: % descuento por “3ra edad” (según rango de año de nacimiento) */
  FUNCTION f_desc_3ra_edad(p_anno_nac NUMBER) RETURN NUMBER IS
    v_porc NUMBER := 0;
  BEGIN
    SELECT porcentaje_descto
      INTO v_porc
      FROM porc_descto_3ra_edad
     WHERE p_anno_nac BETWEEN anno_ini AND anno_ter;

    RETURN NVL(v_porc, 0);
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RETURN 0;
  END;

BEGIN
  /* Re-ejecutable: limpiar tabla salida */
  EXECUTE IMMEDIATE 'TRUNCATE TABLE PAGO_MOROSO';

  FOR r IN c_morosos LOOP
    /* Días de atraso (diferencia en días entre fecha pago y vencimiento) */
    v_row.dias_mora := TRUNC(r.fecha_pago - r.fecha_venc_pago);
    v_row.especialidad := r.especialidad;

    /* Tarifa por día según especialidad (VARRAY Tabla 1) */
    IF v_row.especialidad IN ('Cirugía General','Dermatología') THEN
      v_tarifa_dia := v_multas(1);
    ELSIF v_row.especialidad IN ('Ortopedia y Traumatología','Ortopedia','Traumatología') THEN
      v_tarifa_dia := v_multas(2);
    ELSIF v_row.especialidad IN ('Inmunología','Otorrinolaringología') THEN
      v_tarifa_dia := v_multas(3);
    ELSIF v_row.especialidad IN ('Fisiatría','Medicina Interna','Fisiatría y Medicina Interna') THEN
      v_tarifa_dia := v_multas(4);
    ELSIF v_row.especialidad IN ('Medicina General') THEN
      v_tarifa_dia := v_multas(5);
    ELSIF v_row.especialidad IN ('Psiquiatría','Psiquiatría Adultos') THEN
      v_tarifa_dia := v_multas(6);
    ELSIF v_row.especialidad IN ('Cirugía Digestiva','Reumatología','Cirugía Digestiva y Reumatología') THEN
      v_tarifa_dia := v_multas(7);
    ELSE
      v_tarifa_dia := 0;
    END IF;

    /* Año nacimiento + descuento por 3ra edad */
    v_anno_nac := EXTRACT(YEAR FROM r.fecha_nac);
    v_desc_porc := f_desc_3ra_edad(v_anno_nac);

    /* Monto multa final: (dias * tarifa) aplicando descuento */
    v_row.monto_multa :=
      ROUND((v_row.dias_mora * v_tarifa_dia) * (1 - (v_desc_porc/100)));

    /* Completar registro */
    v_row.pac_run    := r.pac_run;
    v_row.pac_dv_run := r.dv_run;
    v_row.pac_nombre := REGEXP_REPLACE(r.pac_nombre, '\s+', ' ');
    v_row.ate_id     := r.ate_id;
    v_row.fecha_venc := r.fecha_venc_pago;
    v_row.fecha_pago := r.fecha_pago;

    /* Insert en tabla solicitada */
    INSERT INTO pago_moroso
      (pac_run, pac_dv_run, pac_nombre, ate_id,
       fecha_venc_pago, fecha_pago, dias_morosidad,
       especialidad_atencion, monto_multa)
    VALUES
      (v_row.pac_run, v_row.pac_dv_run, v_row.pac_nombre, v_row.ate_id,
       v_row.fecha_venc, v_row.fecha_pago, v_row.dias_mora,
       v_row.especialidad, v_row.monto_multa);

    v_insertados := v_insertados + 1;
  END LOOP;

  IF v_insertados = 0 THEN
    DBMS_OUTPUT.PUT_LINE('CASO 1 -> No se encontraron pagos morosos para el año ' || v_anio_proceso);
  ELSE
    DBMS_OUTPUT.PUT_LINE('CASO 1 -> Filas insertadas: ' || v_insertados);
  END IF;

  COMMIT; -- Confirmar transacción

EXCEPTION
  WHEN OTHERS THEN
    ROLLBACK; -- Revertir si hubo error
    DBMS_OUTPUT.PUT_LINE('CASO 1 -> Error: ' || SQLERRM);
END;
/
---------------------------------------------------------------
-- CASO 2: Generar MEDICO_SERVICIO_COMUNIDAD
---------------------------------------------------------------
SET SERVEROUTPUT ON;

DECLARE
  /* Año a procesar por BIND */
  v_anio_proceso NUMBER := :b_anio_proceso;

  TYPE t_destinos IS VARRAY(3) OF VARCHAR2(80);
  v_destinos t_destinos := t_destinos(
    'Servicio de Atención Primaria de Urgencia (SAPU)',
    'Centros de Salud Familiar (CESFAM)',
    'Hospitales del área de la Salud Pública'
  );

  TYPE r_salida IS RECORD (
    unidad           MEDICO_SERVICIO_COMUNIDAD.UNIDAD%TYPE,
    run_medico       MEDICO_SERVICIO_COMUNIDAD.RUN_MEDICO%TYPE,
    nombre_medico    MEDICO_SERVICIO_COMUNIDAD.NOMBRE_MEDICO%TYPE,
    correo_inst      MEDICO_SERVICIO_COMUNIDAD.CORREO_INSTITUCIONAL%TYPE,
    total_atenciones MEDICO_SERVICIO_COMUNIDAD.TOTAL_ATEN_MEDICAS%TYPE,
    destino          MEDICO_SERVICIO_COMUNIDAD.DESTINACION%TYPE
  );
  v_row r_salida;

  v_insertados NUMBER := 0;
  v_reset_ok   BOOLEAN := TRUE;

  CURSOR c_medicos IS
    SELECT
      u.nombre AS unidad,
      m.med_run AS run_medico,
      m.dv_run  AS dv_medico,
      (m.pnombre || ' ' || NVL(m.snombre,'') || ' ' || m.apaterno || ' ' || m.amaterno) AS nombre_medico,
      m.apaterno AS ap_paterno,
      COUNT(a.ate_id) AS total_atenciones
    FROM medico m
    JOIN unidad u
      ON u.uni_id = m.uni_id
    LEFT JOIN atencion a
      ON a.med_run = m.med_run
     AND EXTRACT(YEAR FROM a.fecha_atencion) = v_anio_proceso
    GROUP BY
      u.nombre,
      m.med_run, m.dv_run,
      m.pnombre, m.snombre, m.apaterno, m.amaterno,
      m.apaterno
    ORDER BY
      u.nombre ASC,
      m.apaterno ASC;

   FUNCTION f_correo(p_unidad VARCHAR2, p_apaterno VARCHAR2, p_run NUMBER) RETURN VARCHAR2 IS
    v_u2     VARCHAR2(2);
    v_ap2    VARCHAR2(2);
    v_run    VARCHAR2(20);
    v_last3  VARCHAR2(3);
    v_mail   VARCHAR2(200);
  BEGIN
    v_u2 := LOWER(SUBSTR(TRIM(p_unidad), 1, 2));
    v_ap2 := LOWER(SUBSTR(TRIM(p_apaterno), LENGTH(TRIM(p_apaterno)) - 2, 2));
    v_run := TO_CHAR(p_run);
    v_last3 := SUBSTR(v_run, GREATEST(LENGTH(v_run) - 2, 1), 3);
    v_mail := v_u2 || v_ap2 || v_last3 || '@medicoktk.cl';
    RETURN SUBSTR(v_mail, 1, 25);
  END;

  /* Destinación según Tabla 2 */
  FUNCTION f_destino(p_unidad VARCHAR2, p_total NUMBER) RETURN VARCHAR2 IS
  BEGIN
    IF p_unidad IN ('Atención Adulto','Atención Ambulatoria','Atención Adulto y Atención Ambulatoria') THEN
      RETURN v_destinos(1);

    ELSIF p_unidad = 'Atención Urgencia' THEN
      IF p_total BETWEEN 0 AND 3 THEN RETURN v_destinos(1); ELSE RETURN v_destinos(3); END IF;

    ELSIF p_unidad IN ('Cardiología','Oncología','Cardiología y Oncología') THEN
      RETURN v_destinos(3);

    ELSIF p_unidad IN ('Cirugía','Cirugía Plástica','Cirugía y Cirugía Plástica') THEN
      IF p_total BETWEEN 0 AND 3 THEN RETURN v_destinos(1); ELSE RETURN v_destinos(3); END IF;

    ELSIF p_unidad = 'Paciente Crítico' THEN
      RETURN v_destinos(3);

    ELSIF p_unidad IN ('Psiquiatría','Salud Mental','Psiquiatría y Salud Mental') THEN
      RETURN v_destinos(2);

    ELSIF p_unidad = 'Traumatología Adulto' THEN
      IF p_total BETWEEN 0 AND 3 THEN RETURN v_destinos(1); ELSE RETURN v_destinos(3); END IF;

    ELSE
      RETURN v_destinos(3);
    END IF;
  END;

BEGIN
  /* Vaciar tabla destino */
  EXECUTE IMMEDIATE 'TRUNCATE TABLE MEDICO_SERVICIO_COMUNIDAD';

  /* Intentar reiniciar IDENTITY para que el ID no pase 99 (NUMBER(2)) */
  BEGIN
    EXECUTE IMMEDIATE
      'ALTER TABLE MEDICO_SERVICIO_COMUNIDAD MODIFY ID_MED_SCOMUN GENERATED ALWAYS AS IDENTITY (START WITH 1)';
  EXCEPTION
    WHEN OTHERS THEN
      v_reset_ok := FALSE;
      DBMS_OUTPUT.PUT_LINE('CASO 2 -> Aviso: no se pudo reiniciar IDENTITY. '||SQLERRM);
      DBMS_OUTPUT.PUT_LINE('CASO 2 -> Si ocurre ORA-01438, solución: agrandar ID_MED_SCOMUN a NUMBER(4).');
  END;

  
  IF NOT v_reset_ok THEN
    ROLLBACK;
    RETURN;
  END IF;

  /* Insertar datos */
  FOR r IN c_medicos LOOP
    v_row.unidad := SUBSTR(r.unidad, 1, 50);
    v_row.run_medico := SUBSTR(TO_CHAR(r.run_medico) || '-' || r.dv_medico, 1, 15);
    v_row.nombre_medico := SUBSTR(REGEXP_REPLACE(r.nombre_medico, '\s+', ' '), 1, 50);


    v_row.total_atenciones := LEAST(r.total_atenciones, 99);

    v_row.destino := SUBSTR(f_destino(r.unidad, r.total_atenciones), 1, 50);
    v_row.correo_inst := f_correo(r.unidad, r.ap_paterno, r.run_medico);

    
    INSERT INTO medico_servicio_comunidad
      (unidad, run_medico, nombre_medico, correo_institucional, total_aten_medicas, destinacion)
    VALUES
      (v_row.unidad, v_row.run_medico, v_row.nombre_medico, v_row.correo_inst,
       v_row.total_atenciones, v_row.destino);

    v_insertados := v_insertados + 1;

    /* Seguridad extra: no más de 99 filas (por el ID NUMBER(2)) */
    EXIT WHEN v_insertados >= 99;
  END LOOP;

  DBMS_OUTPUT.PUT_LINE('CASO 2 -> Filas insertadas: ' || v_insertados);

  COMMIT; -- Confirmar transacción

EXCEPTION
  WHEN OTHERS THEN
    ROLLBACK; -- Revertir si hubo error
    DBMS_OUTPUT.PUT_LINE('CASO 2 -> Error: ' || SQLERRM);
END;
/
---------------------------------------------------------------
-- CONSULTAS DE VERIFICACIÓN
---------------------------------------------------------------

-- Ver resultado Caso 1
SELECT * FROM pago_moroso ORDER BY fecha_venc_pago, pac_nombre;

-- Ver resultado Caso 2
SELECT * FROM medico_servicio_comunidad ORDER BY unidad, nombre_medico;
