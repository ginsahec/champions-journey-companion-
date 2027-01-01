-- Champion's Journey Companion: esquema inicial para Supabase DEV.
-- FUENTE: exportacion pg_dump de produccion (PostgreSQL 17.12).
-- CANDIDATO SIN EJECUTAR. NO aplicar en produccion.
-- Requiere proyecto Supabase DEV limpio, auth.uid(), auth.users y pgcrypto en extensions.
-- NO contiene registros de partidas ni datos de referencia.
-- Se excluye rls_auto_enable: funcion de event trigger administrada por la plataforma.
-- Los privilegios se restauran de forma explicita y deben auditarse en DEV.
-- No ejecutar hasta revisar y probar en un entorno local aislado.

BEGIN;

--
-- Name: add_my_pokemon(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.add_my_pokemon(p_game_id uuid, p_number integer) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_player uuid;v_slot integer;v_catalog public.pokemon_catalog%ROWTYPE;v_new uuid;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sesión requerida'; END IF;
 SELECT id INTO v_player FROM public.game_players
 WHERE game_id=p_game_id AND user_id=auth.uid();
 IF v_player IS NULL THEN RAISE EXCEPTION 'No perteneces a esta partida'; END IF;
 SELECT * INTO v_catalog FROM public.pokemon_catalog WHERE pokemon_number=p_number;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pokémon no disponible en el catálogo piloto'; END IF;
 -- Bloquea la fila del entrenador para serializar altas concurrentes.
 PERFORM 1 FROM public.game_players WHERE id=v_player FOR UPDATE;
 SELECT n INTO v_slot FROM generate_series(1,6) AS n
 WHERE NOT EXISTS(SELECT 1 FROM public.player_pokemon
                  WHERE player_id=v_player AND location='team' AND team_slot=n)
 ORDER BY n LIMIT 1;
 IF v_slot IS NULL THEN RAISE EXCEPTION 'Equipo completo (6 Pokémon)'; END IF;
 INSERT INTO public.player_pokemon(game_id,player_id,pokemon_number,pokemon_name,
 hp_max,hp_current,attack_base,critical_dice,location,team_slot)
 VALUES(p_game_id,v_player,v_catalog.pokemon_number,v_catalog.name,
 v_catalog.hp_max,v_catalog.hp_max,v_catalog.attack_base,v_catalog.critical_dice,'team',v_slot)
 RETURNING id INTO v_new;
 RETURN v_new;
END $$;


--
-- Name: change_my_pokemon_hp(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.change_my_pokemon_hp(p_pokemon_id uuid, p_delta integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_hp integer;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sesión requerida'; END IF;
 IF p_delta IS NULL OR abs(p_delta)>50 THEN RAISE EXCEPTION 'Cambio de PS no válido'; END IF;
 UPDATE public.player_pokemon pp SET hp_current=greatest(0,least(pp.hp_max,pp.hp_current+p_delta))
 WHERE pp.id=p_pokemon_id AND EXISTS
 (SELECT 1 FROM public.game_players gp WHERE gp.id=pp.player_id AND gp.user_id=auth.uid())
 RETURNING pp.hp_current INTO v_hp;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pokémon no encontrado o sin permiso'; END IF;
 RETURN v_hp;
END $$;


--
-- Name: choose_my_starter(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.choose_my_starter(p_game_id uuid, p_starter_number integer) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_player uuid;
    v_existing integer;
    v_pokemon uuid;
BEGIN
    -- 1. Comprobar autenticación.
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Sesión requerida';
    END IF;

    -- 2. Identificar al entrenador.
    SELECT id INTO v_player
    FROM public.game_players
    WHERE game_id = p_game_id
      AND user_id = auth.uid();

    IF v_player IS NULL THEN
        RAISE EXCEPTION 'No perteneces a esta partida';
    END IF;

    -- 3. Bloquear la fila para evitar elecciones simultáneas.
    PERFORM 1
    FROM public.game_players
    WHERE id = v_player
    FOR UPDATE;

    -- 4. Comprobar que no haya elegido antes.
    IF EXISTS (
        SELECT 1
        FROM public.starter_choices
        WHERE player_id = v_player
    ) THEN
        RAISE EXCEPTION 'Ya has elegido tu Pokémon inicial';
    END IF;

    -- 5. Proteger las partidas existentes.
    SELECT COUNT(*) INTO v_existing
    FROM public.player_pokemon
    WHERE player_id = v_player;

    IF v_existing > 0 THEN
        RAISE EXCEPTION
            'Este entrenador ya tiene Pokémon. Se conserva su equipo.';
    END IF;

    -- 6. Comprobar que sea uno de los iniciales permitidos.
    IF p_starter_number NOT IN (
        1, 4, 7, 25, 133,
        152, 155, 158,
        252, 255, 258
    ) THEN
        RAISE EXCEPTION 'Pokémon inicial no permitido';
    END IF;

    -- 7. Incorporar el Pokémon utilizando la función existente.
    v_pokemon := public.add_my_pokemon(
        p_game_id,
        p_starter_number
    );

    -- 8. Registrar la elección.
    INSERT INTO public.starter_choices (
        player_id,
        game_id,
        starter_number
    )
    VALUES (
        v_player,
        p_game_id,
        p_starter_number
    );

    RETURN v_pokemon;
END;
$$;


--
-- Name: create_game(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_game(p_player_name text, p_game_name text DEFAULT 'Nueva aventura'::text) RETURNS TABLE(game_id uuid, game_code text, player_id uuid)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_user_id UUID;
    v_game_id UUID;
    v_player_id UUID;
    v_code TEXT;
    v_attempt INTEGER;
BEGIN

    -- 1. Identificar al usuario conectado

    v_user_id := auth.uid();

    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Debes iniciar sesion';
    END IF;

    -- 2. Validar nombre del entrenador

    IF p_player_name IS NULL
       OR length(trim(p_player_name)) NOT BETWEEN 1 AND 40 THEN

        RAISE EXCEPTION
            'Nombre de entrenador no valido';

    END IF;

    -- 3. Validar nombre de la partida

    IF p_game_name IS NULL
       OR length(trim(p_game_name)) NOT BETWEEN 1 AND 80 THEN

        RAISE EXCEPTION
            'Nombre de partida no valido';

    END IF;

    -- 4. Generar codigo aleatorio de 8 caracteres
    -- CORRECCION: usar extensions.gen_random_bytes

    FOR v_attempt IN 1..10 LOOP

        v_code := upper(
            pg_catalog.encode(
                extensions.gen_random_bytes(4),
                'hex'
            )
        );

        BEGIN

            INSERT INTO public.games (
                code,
                name,
                host_id,
                status,
                max_players
            )
            VALUES (
                v_code,
                trim(p_game_name),
                v_user_id,
                'waiting',
                4
            )
            RETURNING id INTO v_game_id;

            EXIT;

        EXCEPTION WHEN unique_violation THEN

            IF v_attempt = 10 THEN
                RAISE EXCEPTION
                    'No se pudo generar un codigo unico';
            END IF;

        END;

    END LOOP;

    -- 5. Registrar al anfitrion como jugador 1

    INSERT INTO public.game_players (
        game_id,
        user_id,
        name,
        player_number
    )
    VALUES (
        v_game_id,
        v_user_id,
        trim(p_player_name),
        1
    )
    RETURNING id INTO v_player_id;

    -- 6. Devolver los datos de la partida

    RETURN QUERY
    SELECT
        v_game_id,
        v_code,
        v_player_id;

END;
$$;


--
-- Name: is_game_member(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_game_member(p_game_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.game_players gp
        WHERE gp.game_id = p_game_id
          AND gp.user_id = (SELECT auth.uid())
    );
$$;


--
-- Name: join_game(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.join_game(p_game_code text, p_player_name text) RETURNS TABLE(game_id uuid, player_id uuid, player_number integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE
    v_user_id UUID;
    v_game public.games%ROWTYPE;
    v_player_id UUID;
    v_player_number INTEGER;
BEGIN

    v_user_id := auth.uid();

    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Debes iniciar sesion';
    END IF;

    IF p_player_name IS NULL
       OR length(trim(p_player_name)) NOT BETWEEN 1 AND 40 THEN
        RAISE EXCEPTION 'Nombre de entrenador no valido';
    END IF;

    IF p_game_code IS NULL
       OR length(trim(p_game_code)) <> 8 THEN
        RAISE EXCEPTION 'Codigo de partida no valido';
    END IF;

    -- Bloquear la partida durante la inscripcion.
    -- Evita que dos jugadores ocupen la misma plaza.

    SELECT *
    INTO v_game
    FROM public.games g
    WHERE g.code = upper(trim(p_game_code))
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Partida no encontrada';
    END IF;

    -- Si ya pertenece a la partida, recuperar su plaza.

    SELECT gp.id, gp.player_number
    INTO v_player_id, v_player_number
    FROM public.game_players gp
    WHERE gp.game_id = v_game.id
      AND gp.user_id = v_user_id;

    IF FOUND THEN
        RETURN QUERY
        SELECT v_game.id, v_player_id, v_player_number;
        RETURN;
    END IF;

    IF v_game.status <> 'waiting' THEN
        RAISE EXCEPTION
            'La partida ya no admite jugadores';
    END IF;

    -- Buscar la primera plaza disponible.

    SELECT n
    INTO v_player_number
    FROM generate_series(1, v_game.max_players) AS n
    WHERE NOT EXISTS (
        SELECT 1
        FROM public.game_players gp
        WHERE gp.game_id = v_game.id
          AND gp.player_number = n
    )
    ORDER BY n
    LIMIT 1;

    IF v_player_number IS NULL THEN
        RAISE EXCEPTION 'La partida esta completa';
    END IF;

    INSERT INTO public.game_players (
        game_id,
        user_id,
        name,
        player_number
    )
    VALUES (
        v_game.id,
        v_user_id,
        trim(p_player_name),
        v_player_number
    )
    RETURNING id INTO v_player_id;

    RETURN QUERY
    SELECT v_game.id, v_player_id, v_player_number;

END;
$$;


--
-- Name: my_wild_combat_action(uuid, text, uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.my_wild_combat_action(p_game_id uuid, p_action text, p_pokemon_id uuid DEFAULT NULL::uuid, p_delta integer DEFAULT NULL::integer) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_player uuid; v_enc public.player_encounters%ROWTYPE; v_cat public.pokemon_catalog%ROWTYPE;
 v_c public.player_wild_combats%ROWTYPE; v_number integer; v_newhp integer;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sesión requerida'; END IF;
 SELECT id INTO v_player FROM public.game_players WHERE game_id=p_game_id AND user_id=auth.uid();
 IF v_player IS NULL THEN RAISE EXCEPTION 'No perteneces a esta partida'; END IF;
 PERFORM 1 FROM public.game_players WHERE id=v_player FOR UPDATE;
 SELECT * INTO v_enc FROM public.player_encounters WHERE player_id=v_player;
 IF p_action='start' THEN
   IF v_enc.player_id IS NULL THEN RAISE EXCEPTION 'Primero realiza un encuentro'; END IF;
   IF v_enc.island <> 'Kinnow' THEN RAISE EXCEPTION 'Combates C2 disponibles solo en Kinnow'; END IF;
   SELECT pokemon_number INTO v_number FROM public.pokemon_catalog WHERE lower(name)=lower(v_enc.pokemon_name);
   IF v_number IS NULL THEN RAISE EXCEPTION 'Pokémon sin estadísticas'; END IF;
   SELECT * INTO v_cat FROM public.pokemon_catalog WHERE pokemon_number=v_number;
   SELECT * INTO v_c FROM public.player_wild_combats WHERE player_id=v_player FOR UPDATE;
   IF v_c.status='active' AND v_c.encounter_rolled_at=v_enc.rolled_at THEN RAISE EXCEPTION 'Ya hay un combate activo para este encuentro'; END IF;
   IF p_pokemon_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.player_pokemon
      WHERE id=p_pokemon_id AND player_id=v_player AND location='team' AND hp_current>0) THEN
      RAISE EXCEPTION 'Selecciona un Pokémon del equipo con PS'; END IF;
   INSERT INTO public.player_wild_combats(player_id,game_id,island,die_1,die_2,encounter_rolled_at,pokemon_number,pokemon_name,hp_max,hp_current,active_pokemon_id,status,started_at,updated_at)
   VALUES(v_player,p_game_id,v_enc.island,v_enc.die_1,v_enc.die_2,v_enc.rolled_at,v_number,v_cat.name,v_cat.hp_max,v_cat.hp_max,p_pokemon_id,'active',now(),now())
   ON CONFLICT(player_id) DO UPDATE SET game_id=EXCLUDED.game_id,island=EXCLUDED.island,
      die_1=EXCLUDED.die_1,die_2=EXCLUDED.die_2,encounter_rolled_at=EXCLUDED.encounter_rolled_at,pokemon_number=EXCLUDED.pokemon_number,
      pokemon_name=EXCLUDED.pokemon_name,hp_max=EXCLUDED.hp_max,hp_current=EXCLUDED.hp_current,
      active_pokemon_id=EXCLUDED.active_pokemon_id,status='active',started_at=now(),updated_at=now();
 ELSIF p_action IN ('damage','heal','switch','abandon') THEN
   SELECT * INTO v_c FROM public.player_wild_combats WHERE player_id=v_player FOR UPDATE;
   IF v_c.player_id IS NULL OR v_c.status<>'active' THEN RAISE EXCEPTION 'No hay combate activo'; END IF;
   IF p_action IN ('damage','heal') THEN
     IF p_delta IS NULL OR p_delta<1 OR p_delta>1000 THEN RAISE EXCEPTION 'Cantidad fuera de rango'; END IF;
     v_newhp:=greatest(0,least(v_c.hp_max,v_c.hp_current + CASE WHEN p_action='damage' THEN -p_delta ELSE p_delta END));
     UPDATE public.player_wild_combats SET hp_current=v_newhp,
       status=CASE WHEN v_newhp=0 THEN 'defeated' ELSE 'active' END,updated_at=now() WHERE player_id=v_player;
   ELSIF p_action='switch' THEN
     IF p_pokemon_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.player_pokemon
       WHERE id=p_pokemon_id AND player_id=v_player AND location='team' AND hp_current>0) THEN
       RAISE EXCEPTION 'Pokémon no disponible en tu equipo'; END IF;
     UPDATE public.player_wild_combats SET active_pokemon_id=p_pokemon_id,updated_at=now() WHERE player_id=v_player;
   ELSE
     UPDATE public.player_wild_combats SET status='abandoned',updated_at=now() WHERE player_id=v_player;
   END IF;
 ELSE RAISE EXCEPTION 'Acción desconocida'; END IF;
 SELECT * INTO v_c FROM public.player_wild_combats WHERE player_id=v_player;
 RETURN jsonb_build_object('status',v_c.status,'pokemon_name',v_c.pokemon_name,
 'hp_current',v_c.hp_current,'hp_max',v_c.hp_max,'active_pokemon_id',v_c.active_pokemon_id);
END $$;


--
-- Name: prevent_wild_combat_replay(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prevent_wild_combat_replay() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
BEGIN
  IF OLD.status IN ('defeated','abandoned')
     AND NEW.status='active'
     AND NEW.encounter_rolled_at=OLD.encounter_rolled_at
     AND NEW.player_id=OLD.player_id THEN
    RAISE EXCEPTION 'Este encuentro ya terminó. Busca otro Pokémon para iniciar un nuevo combate';
  END IF;
  RETURN NEW;
END $$;


--
-- Name: roll_my_encounter(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.roll_my_encounter(p_game_id uuid, p_island text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_player uuid; v_d1 smallint; v_d2 smallint; v_name text;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sesión requerida'; END IF;
 SELECT id INTO v_player FROM public.game_players
 WHERE game_id=p_game_id AND user_id=auth.uid();
 IF v_player IS NULL THEN RAISE EXCEPTION 'No perteneces a esta partida'; END IF;
 IF p_island NOT IN ('Kinnow','Ascorbia','Corteza') OR p_island IS NULL THEN
   RAISE EXCEPTION 'Isla no disponible'; END IF;
 -- Serializa tiradas simultaneas del mismo entrenador.
 PERFORM 1 FROM public.game_players WHERE id=v_player FOR UPDATE;
 v_d1 := floor(random()*6)::smallint+1;
 v_d2 := floor(random()*6)::smallint+1;
 SELECT pokemon_name INTO v_name FROM public.encounter_lookup
 WHERE island=p_island AND die_1=v_d1 AND die_2=v_d2;
 IF v_name IS NULL THEN RAISE EXCEPTION 'Tabla de encuentros incompleta'; END IF;
 INSERT INTO public.player_encounters(player_id,game_id,island,die_1,die_2,pokemon_name,rolled_at)
 VALUES(v_player,p_game_id,p_island,v_d1,v_d2,v_name,now())
 ON CONFLICT(player_id) DO UPDATE SET game_id=EXCLUDED.game_id,island=EXCLUDED.island,
 die_1=EXCLUDED.die_1,die_2=EXCLUDED.die_2,pokemon_name=EXCLUDED.pokemon_name,rolled_at=now();
 RETURN jsonb_build_object('island',p_island,'die_1',v_d1,'die_2',v_d2,'pokemon_name',v_name);
END $$;




--
-- Name: game_players; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.game_players (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    game_id uuid NOT NULL,
    user_id uuid NOT NULL,
    name text NOT NULL,
    player_number integer NOT NULL,
    money integer DEFAULT 0 NOT NULL,
    xp_tank integer DEFAULT 0 NOT NULL,
    badges integer DEFAULT 0 NOT NULL,
    egg_turns integer DEFAULT 0 NOT NULL,
    revives integer DEFAULT 0 NOT NULL,
    current_island text DEFAULT 'valencia'::text NOT NULL,
    current_position integer DEFAULT 0 NOT NULL,
    is_ready boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT game_players_badges_check CHECK (((badges >= 0) AND (badges <= 4))),
    CONSTRAINT game_players_current_position_check CHECK ((current_position >= 0)),
    CONSTRAINT game_players_egg_turns_check CHECK (((egg_turns >= 0) AND (egg_turns <= 4))),
    CONSTRAINT game_players_money_check CHECK ((money >= 0)),
    CONSTRAINT game_players_name_check CHECK (((char_length(name) >= 1) AND (char_length(name) <= 40))),
    CONSTRAINT game_players_player_number_check CHECK (((player_number >= 1) AND (player_number <= 4))),
    CONSTRAINT game_players_revives_check CHECK ((revives >= 0)),
    CONSTRAINT game_players_xp_tank_check CHECK ((xp_tank >= 0))
);


--
-- Name: update_my_trainer(uuid, integer, integer, integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_my_trainer(p_game_id uuid, p_money_delta integer DEFAULT 0, p_xp_delta integer DEFAULT 0, p_badges_delta integer DEFAULT 0, p_egg_delta integer DEFAULT 0, p_revives_delta integer DEFAULT 0) RETURNS public.game_players
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
DECLARE v_player public.game_players%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sesión requerida'; END IF;
 IF abs(p_money_delta)>10000 OR abs(p_xp_delta)>1000 OR abs(p_badges_delta)>1
 OR abs(p_egg_delta)>1 OR abs(p_revives_delta)>10 THEN
   RAISE EXCEPTION 'Cambio fuera del límite permitido';
 END IF;
 UPDATE public.game_players gp SET
   money=greatest(0,least(999999,gp.money+p_money_delta)),
   xp_tank=greatest(0,least(999999,gp.xp_tank+p_xp_delta)),
   badges=greatest(0,least(4,gp.badges+p_badges_delta)),
   egg_turns=greatest(0,least(4,gp.egg_turns+p_egg_delta)),
   revives=greatest(0,least(999,gp.revives+p_revives_delta))
 WHERE gp.game_id=p_game_id AND gp.user_id=auth.uid()
 RETURNING gp.* INTO v_player;
 IF NOT FOUND THEN RAISE EXCEPTION 'No perteneces a esta partida'; END IF;
 RETURN v_player;
END $$;


--
-- Name: encounter_lookup; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.encounter_lookup (
    island text NOT NULL,
    die_1 smallint NOT NULL,
    die_2 smallint NOT NULL,
    pokemon_name text NOT NULL,
    CONSTRAINT encounter_lookup_die_1_check CHECK (((die_1 >= 1) AND (die_1 <= 6))),
    CONSTRAINT encounter_lookup_die_2_check CHECK (((die_2 >= 1) AND (die_2 <= 6)))
);


--
-- Name: games; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.games (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code text NOT NULL,
    name text DEFAULT 'Nueva aventura'::text NOT NULL,
    host_id uuid NOT NULL,
    status text DEFAULT 'waiting'::text NOT NULL,
    current_turn integer DEFAULT 1 NOT NULL,
    current_player uuid,
    max_players integer DEFAULT 4 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT games_current_turn_check CHECK ((current_turn >= 1)),
    CONSTRAINT games_max_players_check CHECK (((max_players >= 1) AND (max_players <= 4))),
    CONSTRAINT games_status_check CHECK ((status = ANY (ARRAY['waiting'::text, 'playing'::text, 'finished'::text])))
);


--
-- Name: player_encounters; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.player_encounters (
    player_id uuid NOT NULL,
    game_id uuid NOT NULL,
    island text NOT NULL,
    die_1 smallint NOT NULL,
    die_2 smallint NOT NULL,
    pokemon_name text NOT NULL,
    rolled_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT player_encounters_die_1_check CHECK (((die_1 >= 1) AND (die_1 <= 6))),
    CONSTRAINT player_encounters_die_2_check CHECK (((die_2 >= 1) AND (die_2 <= 6)))
);


--
-- Name: player_pokemon; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.player_pokemon (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    game_id uuid NOT NULL,
    player_id uuid NOT NULL,
    pokemon_number integer NOT NULL,
    pokemon_name text NOT NULL,
    nickname text,
    hp_max integer NOT NULL,
    hp_current integer NOT NULL,
    xp integer DEFAULT 0 NOT NULL,
    attack_base integer DEFAULT 0 NOT NULL,
    critical_dice integer,
    status text DEFAULT 'normal'::text NOT NULL,
    location text DEFAULT 'team'::text NOT NULL,
    team_slot integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT player_pokemon_attack_base_check CHECK ((attack_base >= 0)),
    CONSTRAINT player_pokemon_check CHECK (((hp_current >= 0) AND (hp_current <= hp_max))),
    CONSTRAINT player_pokemon_check1 CHECK ((((location = 'team'::text) AND (team_slot IS NOT NULL)) OR ((location = 'pc'::text) AND (team_slot IS NULL)))),
    CONSTRAINT player_pokemon_hp_max_check CHECK ((hp_max > 0)),
    CONSTRAINT player_pokemon_location_check CHECK ((location = ANY (ARRAY['team'::text, 'pc'::text]))),
    CONSTRAINT player_pokemon_pokemon_number_check CHECK (((pokemon_number >= 1) AND (pokemon_number <= 386))),
    CONSTRAINT player_pokemon_team_slot_check CHECK (((team_slot >= 1) AND (team_slot <= 6))),
    CONSTRAINT player_pokemon_xp_check CHECK ((xp >= 0))
);


--
-- Name: player_wild_combats; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.player_wild_combats (
    player_id uuid NOT NULL,
    game_id uuid NOT NULL,
    island text NOT NULL,
    die_1 smallint NOT NULL,
    die_2 smallint NOT NULL,
    encounter_rolled_at timestamp with time zone NOT NULL,
    pokemon_number integer NOT NULL,
    pokemon_name text NOT NULL,
    hp_max integer NOT NULL,
    hp_current integer NOT NULL,
    active_pokemon_id uuid,
    status text DEFAULT 'active'::text NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT player_wild_combats_check CHECK (((hp_current >= 0) AND (hp_current <= hp_max))),
    CONSTRAINT player_wild_combats_hp_max_check CHECK ((hp_max > 0)),
    CONSTRAINT player_wild_combats_status_check CHECK ((status = ANY (ARRAY['active'::text, 'defeated'::text, 'abandoned'::text])))
);


--
-- Name: pokemon_catalog; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pokemon_catalog (
    pokemon_number integer NOT NULL,
    name text NOT NULL,
    hp_max integer NOT NULL,
    attack_base integer NOT NULL,
    critical_dice integer NOT NULL,
    evolution_note text,
    source_note text NOT NULL,
    CONSTRAINT pokemon_catalog_attack_base_check CHECK ((attack_base >= 0)),
    CONSTRAINT pokemon_catalog_critical_dice_check CHECK ((critical_dice = ANY (ARRAY[4, 6, 8, 10, 12, 20]))),
    CONSTRAINT pokemon_catalog_hp_max_check CHECK ((hp_max > 0))
);


--
-- Name: starter_choices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.starter_choices (
    player_id uuid NOT NULL,
    game_id uuid NOT NULL,
    starter_number integer NOT NULL,
    chosen_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT valid_starter_number CHECK ((starter_number = ANY (ARRAY[1, 4, 7, 25, 133, 152, 155, 158, 252, 255, 258])))
);


--
-- Name: encounter_lookup encounter_lookup_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.encounter_lookup
    ADD CONSTRAINT encounter_lookup_pkey PRIMARY KEY (island, die_1, die_2);


--
-- Name: game_players game_players_game_id_player_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.game_players
    ADD CONSTRAINT game_players_game_id_player_number_key UNIQUE (game_id, player_number);


--
-- Name: game_players game_players_game_id_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.game_players
    ADD CONSTRAINT game_players_game_id_user_id_key UNIQUE (game_id, user_id);


--
-- Name: game_players game_players_id_game_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.game_players
    ADD CONSTRAINT game_players_id_game_id_key UNIQUE (id, game_id);


--
-- Name: game_players game_players_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.game_players
    ADD CONSTRAINT game_players_pkey PRIMARY KEY (id);


--
-- Name: games games_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.games
    ADD CONSTRAINT games_code_key UNIQUE (code);


--
-- Name: games games_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.games
    ADD CONSTRAINT games_pkey PRIMARY KEY (id);


--
-- Name: player_encounters player_encounters_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_encounters
    ADD CONSTRAINT player_encounters_pkey PRIMARY KEY (player_id);


--
-- Name: player_pokemon player_pokemon_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_pokemon
    ADD CONSTRAINT player_pokemon_pkey PRIMARY KEY (id);


--
-- Name: player_wild_combats player_wild_combats_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_wild_combats
    ADD CONSTRAINT player_wild_combats_pkey PRIMARY KEY (player_id);


--
-- Name: pokemon_catalog pokemon_catalog_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pokemon_catalog
    ADD CONSTRAINT pokemon_catalog_pkey PRIMARY KEY (pokemon_number);


--
-- Name: starter_choices starter_choices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.starter_choices
    ADD CONSTRAINT starter_choices_pkey PRIMARY KEY (player_id);


--
-- Name: idx_game_players_game; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_game_players_game ON public.game_players USING btree (game_id);


--
-- Name: idx_games_code; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_games_code ON public.games USING btree (code);


--
-- Name: idx_player_pokemon_player; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_player_pokemon_player ON public.player_pokemon USING btree (player_id);


--
-- Name: player_pokemon_team_slot_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX player_pokemon_team_slot_unique ON public.player_pokemon USING btree (player_id, team_slot) WHERE (location = 'team'::text);


--
-- Name: player_wild_combats trg_prevent_wild_combat_replay; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_prevent_wild_combat_replay BEFORE UPDATE ON public.player_wild_combats FOR EACH ROW EXECUTE FUNCTION public.prevent_wild_combat_replay();


--
-- Name: game_players game_players_game_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.game_players
    ADD CONSTRAINT game_players_game_id_fkey FOREIGN KEY (game_id) REFERENCES public.games(id) ON DELETE CASCADE;


--
-- Name: game_players game_players_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.game_players
    ADD CONSTRAINT game_players_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id);


--
-- Name: games games_host_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.games
    ADD CONSTRAINT games_host_id_fkey FOREIGN KEY (host_id) REFERENCES auth.users(id);


--
-- Name: player_encounters player_encounters_game_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_encounters
    ADD CONSTRAINT player_encounters_game_id_fkey FOREIGN KEY (game_id) REFERENCES public.games(id) ON DELETE CASCADE;


--
-- Name: player_encounters player_encounters_island_die_1_die_2_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_encounters
    ADD CONSTRAINT player_encounters_island_die_1_die_2_fkey FOREIGN KEY (island, die_1, die_2) REFERENCES public.encounter_lookup(island, die_1, die_2);


--
-- Name: player_encounters player_encounters_player_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_encounters
    ADD CONSTRAINT player_encounters_player_id_fkey FOREIGN KEY (player_id) REFERENCES public.game_players(id) ON DELETE CASCADE;


--
-- Name: player_pokemon player_pokemon_player_id_game_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_pokemon
    ADD CONSTRAINT player_pokemon_player_id_game_id_fkey FOREIGN KEY (player_id, game_id) REFERENCES public.game_players(id, game_id) ON DELETE CASCADE;


--
-- Name: player_wild_combats player_wild_combats_active_pokemon_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_wild_combats
    ADD CONSTRAINT player_wild_combats_active_pokemon_id_fkey FOREIGN KEY (active_pokemon_id) REFERENCES public.player_pokemon(id) ON DELETE SET NULL;


--
-- Name: player_wild_combats player_wild_combats_game_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_wild_combats
    ADD CONSTRAINT player_wild_combats_game_id_fkey FOREIGN KEY (game_id) REFERENCES public.games(id) ON DELETE CASCADE;


--
-- Name: player_wild_combats player_wild_combats_player_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_wild_combats
    ADD CONSTRAINT player_wild_combats_player_id_fkey FOREIGN KEY (player_id) REFERENCES public.game_players(id) ON DELETE CASCADE;


--
-- Name: player_wild_combats player_wild_combats_pokemon_number_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.player_wild_combats
    ADD CONSTRAINT player_wild_combats_pokemon_number_fkey FOREIGN KEY (pokemon_number) REFERENCES public.pokemon_catalog(pokemon_number);


--
-- Name: starter_choices starter_choices_game_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.starter_choices
    ADD CONSTRAINT starter_choices_game_id_fkey FOREIGN KEY (game_id) REFERENCES public.games(id) ON DELETE CASCADE;


--
-- Name: starter_choices starter_choices_player_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.starter_choices
    ADD CONSTRAINT starter_choices_player_id_fkey FOREIGN KEY (player_id) REFERENCES public.game_players(id) ON DELETE CASCADE;


--
-- Name: starter_choices starter_choices_starter_number_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.starter_choices
    ADD CONSTRAINT starter_choices_starter_number_fkey FOREIGN KEY (starter_number) REFERENCES public.pokemon_catalog(pokemon_number);


--
-- Name: pokemon_catalog Catalog readable by players; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Catalog readable by players" ON public.pokemon_catalog FOR SELECT TO authenticated USING (true);


--
-- Name: games Host can read own games; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Host can read own games" ON public.games FOR SELECT TO authenticated USING ((host_id = ( SELECT auth.uid() AS uid)));


--
-- Name: game_players Members can read game players; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Members can read game players" ON public.game_players FOR SELECT TO authenticated USING (( SELECT public.is_game_member(game_players.game_id) AS is_game_member));


--
-- Name: games Members can read games; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Members can read games" ON public.games FOR SELECT TO authenticated USING (( SELECT public.is_game_member(games.id) AS is_game_member));


--
-- Name: player_pokemon Players can read own pokemon; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Players can read own pokemon" ON public.player_pokemon FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.game_players gp
  WHERE ((gp.id = player_pokemon.player_id) AND (gp.user_id = ( SELECT auth.uid() AS uid))))));


--
-- Name: game_players Players can read own profile; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Players can read own profile" ON public.game_players FOR SELECT TO authenticated USING ((user_id = ( SELECT auth.uid() AS uid)));


--
-- Name: games Users can create own games; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can create own games" ON public.games FOR INSERT TO authenticated WITH CHECK ((host_id = ( SELECT auth.uid() AS uid)));


--
-- Name: encounter_lookup; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.encounter_lookup ENABLE ROW LEVEL SECURITY;

--
-- Name: player_encounters encounter_read_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY encounter_read_own ON public.player_encounters FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.game_players gp
  WHERE ((gp.id = player_encounters.player_id) AND (gp.game_id = player_encounters.game_id) AND (gp.user_id = ( SELECT auth.uid() AS uid))))));


--
-- Name: game_players; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.game_players ENABLE ROW LEVEL SECURITY;

--
-- Name: games; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.games ENABLE ROW LEVEL SECURITY;

--
-- Name: player_encounters; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.player_encounters ENABLE ROW LEVEL SECURITY;

--
-- Name: player_pokemon; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.player_pokemon ENABLE ROW LEVEL SECURITY;

--
-- Name: player_wild_combats; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.player_wild_combats ENABLE ROW LEVEL SECURITY;

--
-- Name: pokemon_catalog; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pokemon_catalog ENABLE ROW LEVEL SECURITY;

--
-- Name: starter_choices; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.starter_choices ENABLE ROW LEVEL SECURITY;

--
-- Name: player_wild_combats wild_combat_own_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY wild_combat_own_read ON public.player_wild_combats FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.game_players gp
  WHERE ((gp.id = player_wild_combats.player_id) AND (gp.game_id = player_wild_combats.game_id) AND (gp.user_id = ( SELECT auth.uid() AS uid))))));

-- Los permisos GRANT/REVOKE quedan pendientes de auditoria y migracion separada.
COMMIT;
